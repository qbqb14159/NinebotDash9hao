// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.graphics.Bitmap
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RideBatterySnapshotResolver
import com.zyfzsi.ninebotdash.core.custom.RideHistoryFilter
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicComparison
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReport
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReportEngine
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReportIndexItem
import com.zyfzsi.ninebotdash.core.custom.RideReportPeriodKey
import com.zyfzsi.ninebotdash.core.custom.RideReportPeriodKind
import com.zyfzsi.ninebotdash.custom.CustomFeatureStore
import com.zyfzsi.ninebotdash.custom.recalculatingHistoryMetrics
import com.zyfzsi.ninebotdash.custom.toCoreTrip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private data class PeriodicReportFilterOption(
    val id: String,
    val label: String
)

private data class PeriodicReportComputationPayload(
    val report: RidePeriodicReport,
    val matchedTrips: List<RideAnalyticsTrip>,
    val periods: List<RidePeriodicReportIndexItem>,
    val availableTags: List<String>,
    val availableBatteries: List<PeriodicReportFilterOption>,
    val footprintSegments: List<List<Pair<Double, Double>>>
)

/**
 * 周 / 月 / 年周期骑行报告页面（1:1 对齐 iOS `RidePeriodicReportView`）：
 * - ISO 周一起始周报 / 月报 / 年报切换与历史周期选择器
 * - 标签与电池筛选严格走 `RideHistoryFilter(tag = ..., batteryProfileId = ...)`（REPORT-05）
 * - 轻量触发键 + 递增 `requestGeneration` 后台计算，计算期间禁用分享按钮并丢弃过期结果（REPORT-02/06）
 * - 电费统计严格受 `electricityCostEnabled` 门控（REPORT-03）
 * - 300m 隐私脱敏足迹逐段独立描边预览（REPORT-07/08/10）
 * - 分享海报仅接收 `report.matchedTripIds` 严格过滤出的不可变 `matchedTrips` 快照（REPORT-01）
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RidePeriodicReportScreen(
    customStore: CustomFeatureStore,
    onDismiss: () -> Unit
) {
    val uiState by customStore.uiState.collectAsState()
    val tripsRevision by customStore.tripsContentRevision.collectAsState()
    val metadataRevision by customStore.metadataRevision.collectAsState()
    val privacyZones by customStore.privacyZones.collectAsState()
    val privacyStorageState by customStore.privacyStorageState.collectAsState()

    var selectedKind by remember { mutableStateOf(RideReportPeriodKind.WEEK) }
    var selectedPeriodKey by remember {
        mutableStateOf(
            RideReportPeriodKey.from(
                timestampSec = System.currentTimeMillis() / 1000.0,
                kind = RideReportPeriodKind.WEEK
            )
        )
    }
    var selectedTag by remember { mutableStateOf<String?>(null) }
    var selectedBatteryProfileId by remember { mutableStateOf<String?>(null) }

    var showPeriodPicker by remember { mutableStateOf(false) }
    var showSharePoster by remember { mutableStateOf(false) }

    var requestGeneration by remember { mutableLongStateOf(0L) }
    var isComputing by remember { mutableStateOf(true) }
    var payload by remember { mutableStateOf<PeriodicReportComputationPayload?>(null) }

    // Switch kind -> align periodKey to current period of the new kind.
    fun switchKind(newKind: RideReportPeriodKind) {
        if (selectedKind == newKind) return
        selectedKind = newKind
        selectedPeriodKey = RideReportPeriodKey.from(
            timestampSec = System.currentTimeMillis() / 1000.0,
            kind = newKind
        )
    }

    // REPORT-02 / REPORT-06: Lightweight trigger key + monotonic requestGeneration guard.
    val electricityEnabled = uiState.electricityCostEnabled
    val electricityUnitPrice = uiState.electricityUnitPriceCny
    val activePrivacyPolicy = remember(privacyZones, privacyStorageState) {
        customStore.currentPrivacyPolicy(maskStartEndRegion = true)
    }
    LaunchedEffect(
        tripsRevision,
        metadataRevision,
        electricityEnabled,
        electricityUnitPrice,
        selectedKind,
        selectedPeriodKey,
        selectedTag,
        selectedBatteryProfileId,
        activePrivacyPolicy
    ) {
        val gen = requestGeneration + 1L
        requestGeneration = gen
        isComputing = true

        // Capture immutable snapshots before hopping off main thread.
        val tripsSnapshot = uiState.recordedTrips
        val metadataSnapshot = customStore.rideSidecarStore.allMetadata()
        val filter = RideHistoryFilter(
            tag = selectedTag,
            batteryProfileId = selectedBatteryProfileId
        )
        val targetPeriod = selectedPeriodKey
        val targetKind = selectedKind
        val policySnapshot = activePrivacyPolicy

        val computed = withContext(Dispatchers.Default) {
            val coreTrips = tripsSnapshot.map { it.recalculatingHistoryMetrics().toCoreTrip() }
            val periods = RidePeriodicReportEngine.availablePeriods(
                trips = coreTrips,
                kind = targetKind,
                filter = filter,
                metadataByTripId = metadataSnapshot
            )
            val report = RidePeriodicReportEngine.generateReport(
                trips = coreTrips,
                periodKey = targetPeriod,
                filter = filter,
                metadataByTripId = metadataSnapshot,
                electricityPricePerKwh = electricityUnitPrice,
                enableElectricityCost = electricityEnabled,
                includeFootprint = true,
                maskFootprintStartEnd = true,
                privacyPolicy = policySnapshot
            )
            // REPORT-01: Strictly filter matchedTrips by report.matchedTripIds.
            val matchedIdSet = report.matchedTripIds.toHashSet()
            val matchedTrips = if (matchedIdSet.isEmpty()) {
                emptyList()
            } else {
                coreTrips.filter { it.id in matchedIdSet }
            }
            val tags = metadataSnapshot.values
                .flatMap { it.tags }
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .distinct()
                .sorted()
            val batteryMap = LinkedHashMap<String, String>()
            for (meta in metadataSnapshot.values) {
                val uuid = RideBatterySnapshotResolver.normalizedUUID(meta.batteryDeviceUUID)
                val label = RideBatterySnapshotResolver.normalizedLabel(meta.batterySnapshotLabel)
                val key = uuid ?: label ?: continue
                if (!batteryMap.containsKey(key)) {
                    batteryMap[key] = label ?: key
                }
            }
            val batteries = batteryMap.entries
                .map { PeriodicReportFilterOption(it.key, it.value) }
                .sortedBy { it.label }
            val footprintSegments = RidePeriodicSharePosterRenderer.footprintTracksToPlanarSegments(
                report.footprint.tracks
            )
            PeriodicReportComputationPayload(
                report = report,
                matchedTrips = matchedTrips,
                periods = periods,
                availableTags = tags,
                availableBatteries = batteries,
                footprintSegments = footprintSegments
            )
        }

        // Discard stale background results if a newer request has started.
        if (gen == requestGeneration) {
            payload = computed
            isComputing = false
        }
    }

    val currentPayload = payload
    val canShare = !isComputing && currentPayload != null && privacyStorageState.isHealthy

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background
        ) {
            Scaffold(
                containerColor = MaterialTheme.colorScheme.background,
                topBar = {
                    TopAppBar(
                        title = {
                            Text(
                                text = "骑行周期报告",
                                fontWeight = FontWeight.Bold,
                                fontSize = 18.sp
                            )
                        },
                        navigationIcon = {
                            IconButton(onClick = onDismiss) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                            }
                        },
                        actions = {
                            IconButton(
                                enabled = canShare,
                                onClick = { showSharePoster = true }
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Share,
                                    contentDescription = "分享周期报告海报",
                                    tint = if (canShare) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.35f)
                                    }
                                )
                            }
                        },
                        colors = TopAppBarDefaults.topAppBarColors(
                            containerColor = MaterialTheme.colorScheme.background,
                            titleContentColor = MaterialTheme.colorScheme.onBackground
                        )
                    )
                }
            ) { innerPadding ->
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding)
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    // 1. Period Kind Selector (Week ISO Monday-first / Month / Year)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        RideReportPeriodKind.entries.forEach { kind ->
                            FilterChip(
                                selected = selectedKind == kind,
                                onClick = { switchKind(kind) },
                                label = {
                                    Text(
                                        text = kind.displayName,
                                        fontSize = 13.sp,
                                        fontWeight = if (selectedKind == kind) FontWeight.SemiBold else FontWeight.Normal,
                                        modifier = Modifier.fillMaxWidth(),
                                        textAlign = TextAlign.Center
                                    )
                                },
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }

                    // 2. Period Navigator + History Picker Trigger
                    Card(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 6.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            IconButton(
                                onClick = {
                                    selectedPeriodKey.previousKey()?.let { selectedPeriodKey = it }
                                }
                            ) {
                                Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "上一周期")
                            }
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(10.dp))
                                    .clickable { showPeriodPicker = true }
                                    .padding(vertical = 4.dp),
                                horizontalAlignment = Alignment.CenterHorizontally
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Icon(
                                        Icons.Default.CalendarMonth,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.size(15.dp)
                                    )
                                    Text(
                                        text = selectedPeriodKey.title,
                                        fontWeight = FontWeight.Bold,
                                        fontSize = 15.sp
                                    )
                                }
                                Text(
                                    text = selectedPeriodKey.dateRangeText(),
                                    fontSize = 11.5.sp,
                                    fontFamily = FontFamily.Monospace,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            val currentNowKey = remember(selectedKind) {
                                RideReportPeriodKey.from(System.currentTimeMillis() / 1000.0, selectedKind)
                            }
                            IconButton(
                                enabled = selectedPeriodKey < currentNowKey,
                                onClick = {
                                    selectedPeriodKey.nextKey()?.let { next ->
                                        if (next <= currentNowKey) selectedPeriodKey = next
                                    }
                                }
                            ) {
                                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = "下一周期")
                            }
                        }
                    }

                    // 3. Tag & Battery Filters (REPORT-05: strictly tag & batteryProfileId)
                    val availableTags = currentPayload?.availableTags.orEmpty()
                    val availableBatteries = currentPayload?.availableBatteries.orEmpty()
                    if (availableTags.isNotEmpty() || availableBatteries.isNotEmpty()) {
                        Card(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(14.dp),
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                        ) {
                            Column(
                                modifier = Modifier.padding(12.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                if (availableTags.isNotEmpty()) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .horizontalScroll(rememberScrollState()),
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text("标签:", fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        FilterChip(
                                            selected = selectedTag == null,
                                            onClick = { selectedTag = null },
                                            label = { Text("全部", fontSize = 11.sp) }
                                        )
                                        availableTags.forEach { tag ->
                                            FilterChip(
                                                selected = selectedTag == tag,
                                                onClick = { selectedTag = if (selectedTag == tag) null else tag },
                                                label = { Text(tag, fontSize = 11.sp) }
                                            )
                                        }
                                    }
                                }
                                if (availableBatteries.isNotEmpty()) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .horizontalScroll(rememberScrollState()),
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text("电池:", fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        FilterChip(
                                            selected = selectedBatteryProfileId == null,
                                            onClick = { selectedBatteryProfileId = null },
                                            label = { Text("全部电池", fontSize = 11.sp) }
                                        )
                                        availableBatteries.forEach { bat ->
                                            FilterChip(
                                                selected = selectedBatteryProfileId == bat.id,
                                                onClick = {
                                                    selectedBatteryProfileId = if (selectedBatteryProfileId == bat.id) null else bat.id
                                                },
                                                label = {
                                                    Text(bat.label, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                                }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 4. Computing indicator or Report content
                    if (isComputing && currentPayload == null) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(180.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            CircularProgressIndicator()
                        }
                    } else if (currentPayload != null) {
                        val report = currentPayload.report
                        if (isComputing) {
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                        }

                        // 4.1 Hero Summary + 7 Period-over-Period Comparisons
                        PeriodicOverviewCard(
                            report = report,
                            electricityCostEnabled = electricityEnabled
                        )

                        // 4.2 Time-of-Day Distribution
                        if (report.summary.tripCount > 0) {
                            PeriodicTimeOfDayCard(report)
                        }

                        // 4.3 Energy, Electricity Cost (REPORT-03) & Regen Equivalent Km
                        PeriodicEnergyCostCard(
                            report = report,
                            electricityCostEnabled = electricityEnabled,
                            onToggleElectricityCost = { customStore.setElectricityCostEnabled(it) }
                        )

                        // 4.4 Battery Usage Distribution & Non-Mixed Cycles
                        PeriodicBatteryUsageCard(report)

                        // 4.5 5 Personal Records with NEW PR badges
                        if (report.personalRecords.isNotEmpty()) {
                            PeriodicPersonalRecordsCard(report)
                        }

                        // 4.6 300m Privacy-Masked Multi-Segment Footprint Preview (REPORT-07/08/10)
                        PeriodicFootprintPreviewCard(
                            report = report,
                            unwrappedSegments = currentPayload.footprintSegments
                        )
                    }

                    Spacer(Modifier.height(16.dp))
                }
            }
        }
    }

    // Historical Period Selector Dialog
    if (showPeriodPicker) {
        val periods = currentPayload?.periods.orEmpty()
        AlertDialog(
            onDismissRequest = { showPeriodPicker = false },
            title = { Text("选择历史${selectedKind.displayName}", fontWeight = FontWeight.Bold, fontSize = 16.sp) },
            text = {
                if (periods.isEmpty()) {
                    Text("暂无可选历史周期。", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    LazyColumn(
                        modifier = Modifier.height(320.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        items(periods, key = { it.id }) { item ->
                            val isSelected = item.periodKey == selectedPeriodKey
                            Surface(
                                shape = RoundedCornerShape(10.dp),
                                color = if (isSelected) {
                                    MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.65f)
                                } else {
                                    MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f)
                                },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        selectedPeriodKey = item.periodKey
                                        showPeriodPicker = false
                                    }
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = if (item.isCurrentPeriod) "${item.periodKey.title}（当前）" else item.periodKey.title,
                                            fontWeight = FontWeight.SemiBold,
                                            fontSize = 13.5.sp
                                        )
                                        Text(
                                            text = item.dateRangeText,
                                            fontSize = 11.sp,
                                            fontFamily = FontFamily.Monospace,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                    Column(horizontalAlignment = Alignment.End) {
                                        Text(
                                            text = String.format(Locale.US, "%.1f km", item.totalDistanceKm),
                                            fontWeight = FontWeight.Bold,
                                            fontFamily = FontFamily.Monospace,
                                            fontSize = 13.sp,
                                            color = MaterialTheme.colorScheme.primary
                                        )
                                        Text(
                                            text = "${item.tripCount} 趟 · ${item.activeDays} 天",
                                            fontSize = 11.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showPeriodPicker = false }) { Text("关闭") }
            }
        )
    }

    // Share Poster Dialog (REPORT-01: strictly passes immutable matchedTrips snapshot)
    if (showSharePoster && currentPayload != null) {
        val filterSummary = listOfNotNull(
            selectedTag?.let { "标签:$it" },
            selectedBatteryProfileId?.let { id ->
                currentPayload.availableBatteries.firstOrNull { it.id == id }?.label ?: id
            }
        ).joinToString(" · ").takeIf { it.isNotEmpty() }

        RidePeriodicSharePosterDialog(
            report = currentPayload.report,
            matchedTrips = currentPayload.matchedTrips,
            customStore = customStore,
            electricityCostEnabled = electricityEnabled,
            filterSummary = filterSummary,
            onDismiss = { showSharePoster = false }
        )
    }
}

@Composable
private fun PeriodicOverviewCard(
    report: RidePeriodicReport,
    electricityCostEnabled: Boolean
) {
    val s = report.summary
    val cmp = report.comparison
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("周期总览", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = if (report.isInProgress) {
                        "已过 ${report.elapsedDaysInPeriod}/${report.totalDaysInPeriod} 天"
                    } else {
                        "共 ${report.totalDaysInPeriod} 天"
                    },
                    fontSize = 11.5.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            if (s.tripCount == 0) {
                Text(
                    text = "该周期在当前筛选条件下暂无骑行记录。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                return@Column
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PeriodicStatTile(
                    title = "总里程",
                    value = String.format(Locale.US, "%.1f km", s.totalDistanceKm),
                    delta = formatDeltaRatio(cmp?.distanceDeltaRatio),
                    modifier = Modifier.weight(1f)
                )
                PeriodicStatTile(
                    title = "活跃天数 / 连骑",
                    value = "${report.activeRidingDays} 天 · 连骑 ${report.longestStreakDays} 天",
                    delta = formatDeltaRatio(cmp?.activeDaysDeltaRatio),
                    modifier = Modifier.weight(1f)
                )
            }
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PeriodicStatTile(
                    title = "骑行时长",
                    value = TripFormatUtils.formatDuration(s.totalDurationSec),
                    delta = formatDeltaRatio(cmp?.durationDeltaRatio),
                    modifier = Modifier.weight(1f)
                )
                PeriodicStatTile(
                    title = "骑行次数",
                    value = "${s.tripCount} 次",
                    delta = formatDeltaRatio(cmp?.tripCountDeltaRatio),
                    modifier = Modifier.weight(1f)
                )
            }

            // Additional comparison pills (avgWhPerKm, regenWh, gridCost)
            if (cmp != null) {
                PeriodicComparisonStrip(cmp = cmp, electricityCostEnabled = electricityCostEnabled)
            }
        }
    }
}

@Composable
private fun PeriodicComparisonStrip(
    cmp: RidePeriodicComparison,
    electricityCostEnabled: Boolean
) {
    val items = buildList {
        add("均耗环比" to formatDeltaRatio(cmp.avgWhPerKmDeltaRatio))
        add("回充环比" to formatDeltaRatio(cmp.regenWhDeltaRatio))
        if (electricityCostEnabled) {
            add("电费环比" to formatDeltaRatio(cmp.gridCostDeltaRatio))
        }
    }.filter { it.second != null }

    if (items.isEmpty()) return
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        items.forEach { (label, delta) ->
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
            ) {
                Text(
                    text = "$label $delta",
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                )
            }
        }
    }
}

@Composable
private fun PeriodicTimeOfDayCard(report: RidePeriodicReport) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("骑行时段分布", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            report.timeOfDayBuckets.forEach { bucket ->
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(bucket.slot.displayName, fontSize = 12.sp, modifier = Modifier.weight(1f))
                        Text(
                            text = String.format(
                                Locale.US,
                                "%d 次 · %.1f km (%.0f%%)",
                                bucket.tripCount,
                                bucket.distanceKm,
                                bucket.ratio * 100.0
                            ),
                            fontSize = 11.5.sp,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    LinearProgressIndicator(
                        progress = { bucket.ratio.toFloat().coerceIn(0f, 1f) },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(RoundedCornerShape(3.dp))
                    )
                }
            }
        }
    }
}

@Composable
private fun PeriodicEnergyCostCard(
    report: RidePeriodicReport,
    electricityCostEnabled: Boolean,
    onToggleElectricityCost: (Boolean) -> Unit
) {
    val ec = report.energyAndCost
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("能耗、回收与电费", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text("显示电费", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.width(4.dp))
                Switch(
                    checked = electricityCostEnabled,
                    onCheckedChange = onToggleElectricityCost
                )
            }
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PeriodicStatTile(
                    title = "平均能耗",
                    value = ec.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--",
                    delta = null,
                    modifier = Modifier.weight(1f)
                )
                PeriodicStatTile(
                    title = "总耗电 / 回收",
                    value = String.format(Locale.US, "%.0f / %.0f Wh", ec.totalConsumedWh, ec.totalRegenWh),
                    delta = null,
                    modifier = Modifier.weight(1f)
                )
            }
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PeriodicStatTile(
                    title = "回收折算里程",
                    value = ec.regenEquivalentKm?.let { String.format(Locale.US, "+%.2f km", it) } ?: "--",
                    delta = ec.regenRatioPercent?.let { String.format(Locale.US, "占比 %.1f%%", it) },
                    modifier = Modifier.weight(1f)
                )
                if (electricityCostEnabled) {
                    PeriodicStatTile(
                        title = "估算充电电费",
                        value = ec.gridSideCostYuan?.let { String.format(Locale.US, "¥%.2f", it) } ?: "--",
                        delta = ec.batterySideCostYuan?.let { String.format(Locale.US, "电池端 ¥%.2f", it) },
                        modifier = Modifier.weight(1f)
                    )
                } else {
                    PeriodicStatTile(
                        title = "净消耗电量",
                        value = String.format(Locale.US, "%.0f Wh", ec.totalNetWh),
                        delta = "电费统计已关闭",
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }
    }
}

@Composable
private fun PeriodicBatteryUsageCard(report: RidePeriodicReport) {
    val bu = report.batteryUsage
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("电池使用分布与循环", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = bu.equivalentFullCycles?.let { String.format(Locale.US, "等效 %.2f 循环", it) } ?: "防混算保护",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.primary
                )
            }
            if (bu.batteries.isEmpty()) {
                Text("本周期暂无电池使用记录。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                Text(
                    text = "压差持续异常 ${bu.weakCellAlertCount} 趟 · 尖峰（未确认持续）${bu.cellDeltaSpikeCount} 趟",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                bu.batteries.forEach { entry ->
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    text = entry.label,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.weight(1f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = String.format(Locale.US, "%.0f%%", entry.distanceShareRatio * 100.0),
                                    fontSize = 12.sp,
                                    fontFamily = FontFamily.Monospace,
                                    color = MaterialTheme.colorScheme.primary
                                )
                            }
                            Text(
                                text = String.format(
                                    Locale.US,
                                    "%d 趟 · %.1f km · 放电 %.0f Wh%s",
                                    entry.tripCount,
                                    entry.distanceKm,
                                    entry.dischargedWh,
                                    entry.maxCellDeltaMv?.let { " · 峰值压差 ${it}mV" } ?: ""
                                ),
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
            Text(
                text = bu.cycleNote,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun PeriodicPersonalRecordsCard(report: RidePeriodicReport) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("周期个人纪录 (PR)", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            report.personalRecords.forEachIndexed { idx, pr ->
                if (idx > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(pr.title, fontSize = 13.sp, modifier = Modifier.weight(1f))
                    if (pr.isAllTimePR) {
                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = Color(0xFFFF9500).copy(alpha = 0.18f),
                            modifier = Modifier.padding(end = 8.dp)
                        ) {
                            Text(
                                text = "NEW PR",
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                color = Color(0xFFFF9500),
                                modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                            )
                        }
                    }
                    Text(
                        text = pr.valueText,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace
                    )
                }
            }
        }
    }
}

@Composable
private fun PeriodicFootprintPreviewCard(
    report: RidePeriodicReport,
    unwrappedSegments: List<List<Pair<Double, Double>>>
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("周期骑行足迹（300m 隐私脱敏）", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = "${report.footprint.includedTripCount} 条轨迹",
                    fontSize = 11.5.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(176.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(Color(0xFF0D111A)),
                contentAlignment = Alignment.Center
            ) {
                if (unwrappedSegments.isEmpty()) {
                    Text(
                        text = if (report.footprint.privacyMaskedHiddenCount > 0) {
                            "全部轨迹均在起终点 300m 隐私保护圈内，已自动隐藏"
                        } else {
                            "本周期暂无有效 GPS 轨迹足迹"
                        },
                        fontSize = 12.sp,
                        color = Color(0xFF94A3B8),
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(16.dp)
                    )
                } else {
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val pad = 16.dp.toPx()
                        val projected = RidePeriodicSharePosterRenderer.projectSegmentsToCanvas(
                            unwrappedSegments = unwrappedSegments,
                            rectLeft = 0f,
                            rectTop = 0f,
                            rectWidth = size.width,
                            rectHeight = size.height,
                            paddingPx = pad
                        )
                        // REPORT-07/08/10: Stroke EVERY segment independently (0 chords crossing 300m circles).
                        for (seg in projected) {
                            if (seg.size < 2) continue
                            val path = Path().apply {
                                moveTo(seg.first().first, seg.first().second)
                                for (i in 1 until seg.size) {
                                    lineTo(seg[i].first, seg[i].second)
                                }
                            }
                            drawPath(
                                path = path,
                                color = Color(0xFF38BDF8).copy(alpha = 0.85f),
                                style = Stroke(
                                    width = 2.4.dp.toPx(),
                                    cap = StrokeCap.Round,
                                    join = StrokeJoin.Round
                                )
                            )
                        }
                    }
                }
            }

            if (report.footprint.privacyMaskedHiddenCount > 0) {
                Text(
                    text = "已自动隐藏 ${report.footprint.privacyMaskedHiddenCount} 条短途轨迹（脱敏后不足 2 点，不回退原始坐标）。",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun RidePeriodicSharePosterDialog(
    report: RidePeriodicReport,
    matchedTrips: List<RideAnalyticsTrip>,
    customStore: CustomFeatureStore,
    electricityCostEnabled: Boolean,
    filterSummary: String?,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val privacyZones by customStore.privacyZones.collectAsState()
    val privacyStorageState by customStore.privacyStorageState.collectAsState()
    var maskStartEnd by remember { mutableStateOf(true) }
    var isDarkPoster by remember { mutableStateOf(true) }
    var previewBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var isExporting by remember { mutableStateOf(false) }
    var exportError by remember { mutableStateOf<String?>(null) }
    val posterPolicy = remember(maskStartEnd, privacyZones, privacyStorageState) {
        customStore.currentPrivacyPolicy(maskStartEndRegion = maskStartEnd)
    }

    DisposableEffect(Unit) {
        onDispose {
            previewBitmap?.let { if (!it.isRecycled) it.recycle() }
            previewBitmap = null
        }
    }

    LaunchedEffect(report.periodKey.id, matchedTrips.size, posterPolicy, isDarkPoster, electricityCostEnabled) {
        val old = previewBitmap
        val rendered = withContext(Dispatchers.Default) {
            RidePeriodicSharePosterRenderer.renderPeriodicPosterBitmap(
                report = report,
                matchedTrips = matchedTrips,
                maskStartEnd = maskStartEnd,
                isDarkTheme = isDarkPoster,
                electricityCostEnabled = electricityCostEnabled,
                filterSummary = filterSummary,
                widthPx = 540,
                heightPx = 840,
                privacyPolicy = posterPolicy
            )
        }
        previewBitmap = rendered
        if (old != null && !old.isRecycled && old !== rendered) {
            old.recycle()
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("分享周期骑行海报", fontWeight = FontWeight.Bold, fontSize = 16.sp) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Shield, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("起终点 300m 隐私脱敏", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(checked = maskStartEnd, onCheckedChange = { maskStartEnd = it })
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.DarkMode, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("深色海报风格", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(checked = isDarkPoster, onCheckedChange = { isDarkPoster = it })
                }
                if (!posterPolicy.isStorageHealthy) {
                    Text(
                        text = posterPolicy.storageFailureReason ?: "隐私区域存储异常，已阻止海报分享",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.error
                    )
                }

                val bmp = previewBitmap
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(540f / 840f)
                        .clip(RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant),
                    contentAlignment = Alignment.Center
                ) {
                    if (bmp != null && !bmp.isRecycled) {
                        Image(
                            bitmap = bmp.asImageBitmap(),
                            contentDescription = "周期海报预览",
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize()
                        )
                    } else {
                        CircularProgressIndicator(modifier = Modifier.size(24.dp), strokeWidth = 2.dp)
                    }
                }

                exportError?.let { err ->
                    Text(
                        text = "导出失败：$err",
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }
        },
        confirmButton = {
            FilledTonalButton(
                enabled = !isExporting && posterPolicy.isStorageHealthy,
                onClick = {
                    isExporting = true
                    exportError = null
                    val snapMask = maskStartEnd
                    val snapDark = isDarkPoster
                    val snapPolicy = posterPolicy
                    scope.launch {
                        val result = withContext(Dispatchers.IO) {
                            runCatching {
                                RidePeriodicSharePosterRenderer.exportPeriodicPosterPng(
                                    context = context,
                                    report = report,
                                    matchedTrips = matchedTrips,
                                    maskStartEnd = snapMask,
                                    isDarkTheme = snapDark,
                                    electricityCostEnabled = electricityCostEnabled,
                                    filterSummary = filterSummary,
                                    privacyPolicy = snapPolicy
                                )
                            }
                        }
                        isExporting = false
                        result.onSuccess { file ->
                            runCatching {
                                RidePeriodicSharePosterRenderer.sharePeriodicPosterPngFile(
                                    context = context,
                                    file = file,
                                    periodTitle = report.periodKey.title
                                )
                            }.onFailure { err ->
                                exportError = err.message ?: "无法调起系统分享"
                            }
                        }.onFailure { err ->
                            exportError = err.message ?: "海报 PNG 生成失败"
                        }
                    }
                }
            ) {
                if (isExporting) {
                    CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                } else {
                    Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                }
                Spacer(Modifier.width(6.dp))
                Text(if (isExporting) "生成中…" else "分享海报 PNG", fontSize = 12.sp)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    )
}

@Composable
private fun PeriodicStatTile(
    title: String,
    value: String,
    delta: String?,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                fontSize = 10.5.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = value,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (delta != null) {
                Text(
                    text = delta,
                    fontSize = 10.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.primary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

private fun formatDeltaRatio(ratio: Double?): String? {
    if (ratio == null || !ratio.isFinite()) return null
    val pct = (ratio * 100.0).roundToInt()
    return when {
        pct > 0 -> "+$pct%"
        pct < 0 -> "$pct%"
        else -> "持平"
    }
}

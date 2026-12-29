// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.core.custom.RideBatteryLongTermHealthSummary
import com.zyfzsi.ninebotdash.core.custom.RideCellDeltaCategory
import com.zyfzsi.ninebotdash.custom.RecordedTrip
import com.zyfzsi.ninebotdash.custom.TripTrackPoint
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private val RideCellDeltaCategory.title: String
    get() = when (this) {
        RideCellDeltaCategory.SPIKE -> "压差尖峰"
        RideCellDeltaCategory.SUSTAINED -> "持续高压差"
        RideCellDeltaCategory.NONE -> "无高压差"
    }

data class TripCellDeltaPeak(
    val category: RideCellDeltaCategory,
    val millivolts: Int,
    val sample: TripTrackPoint?
) {
    val title: String get() = category.title
    val details: String
        get() {
            val point = sample ?: return "未记录峰值采样，时间和位置未知"
            val time = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.CHINA)
                .format(Date((point.timestamp * 1000.0).toLong()))
            return if (point.hasValidCoordinate) time else "$time · 该点无定位"
        }
}

internal data class TripCellDeltaAlert(val trip: RecordedTrip, val peak: TripCellDeltaPeak)

internal fun cellDeltaAlerts(
    trips: List<RecordedTrip>,
    health: RideBatteryLongTermHealthSummary
): Map<RideCellDeltaCategory, List<TripCellDeltaAlert>> {
    if (health.weakCellAlertCount == 0 && health.cellDeltaSpikeCount == 0) return emptyMap()
    val byId = trips.associateBy { it.id }
    // Health points are chronological. Keep the original archive and never infer a missing peak from a nearby point.
    return health.points.asReversed().asSequence()
        .filter { it.cellDeltaCategory != RideCellDeltaCategory.NONE }
        .groupBy({ it.cellDeltaCategory }) { point ->
            val trip = byId.getValue(point.tripId)
            val peak = requireNotNull(point.maxCellDeltaMv)
            val sample = trip.trackPoints.firstOrNull {
                it.cellDeltaMv == peak && it.timestamp.isFinite() && it.timestamp > 0.0
            }
            TripCellDeltaAlert(trip, TripCellDeltaPeak(point.cellDeltaCategory, peak, sample))
        }
}

@Composable
internal fun CellDeltaAlertLinks(
    alerts: Map<RideCellDeltaCategory, List<TripCellDeltaAlert>>,
    battery: String?,
    onSelectPeak: (RecordedTrip, TripCellDeltaPeak) -> Unit
) {
    var selected by remember(battery) { mutableStateOf<RideCellDeltaCategory?>(null) }
    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (category in listOf(RideCellDeltaCategory.SPIKE, RideCellDeltaCategory.SUSTAINED)) {
            val count = alerts[category].orEmpty().size
            Surface(
                onClick = { selected = category },
                modifier = Modifier.weight(1f),
                shape = RoundedCornerShape(10.dp),
                color = MaterialTheme.colorScheme.surfaceVariant
            ) {
                Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(category.title, fontSize = 12.sp)
                        Text("$count 趟", fontWeight = FontWeight.SemiBold)
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
    }
    val category = selected ?: return
    val rows = alerts[category].orEmpty()
    AlertDialog(
        onDismissRequest = { selected = null },
        title = { Text(category.title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(battery ?: "全部电池", fontWeight = FontWeight.SemiBold)
                if (rows.isEmpty()) {
                    Text("当前筛选下没有${category.title}记录")
                } else {
                    LazyColumn(Modifier.heightIn(max = 440.dp)) {
                        items(rows, key = { it.trip.id }) { alert ->
                            Row(
                                modifier = Modifier.fillMaxWidth().clickable {
                                    selected = null
                                    onSelectPeak(alert.trip, alert.peak)
                                }.padding(vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text("${TripFormatUtils.formatDateHeader(alert.trip.summary.startedAt)} 出发")
                                    Text("峰值 ${alert.peak.millivolts} mV", fontWeight = FontWeight.Bold)
                                    Text(remember(alert.peak) { alert.peak.details }, fontSize = 12.sp)
                                }
                                Icon(Icons.Default.ChevronRight, contentDescription = null)
                            }
                            HorizontalDivider()
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { selected = null }) { Text("关闭") } }
    )
}

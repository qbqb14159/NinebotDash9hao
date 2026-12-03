package com.ninebotfighterhud.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.Place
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticDoctor
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.HUDNavWindowMode
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.services.AppCoordinator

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
                    Text("搜索结果（点击立即开航）", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                items(ui.searchResults, key = { it.id }) { tip ->
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        shape = RoundedCornerShape(18.dp)
                    ) {
                        ListItem(
                            modifier = Modifier.clickable { coordinator.startNavigation(tip) },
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
                                    modifier = Modifier.clickable { coordinator.startNavigation(rec) },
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

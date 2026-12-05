package com.ninebotfighterhud.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.models.HUDAppearanceMode
import com.ninebotfighterhud.app.core.models.HUDNavWindowMode
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.services.AppCoordinator

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThemeGalleryScreen(
    coordinator: AppCoordinator,
    onBack: () -> Unit
) {
    val ui by coordinator.uiState.collectAsState()
    val previewBmp by coordinator.previewBitmap.collectAsState()
    var filterIndex by remember { mutableIntStateOf(0) } // 0=全部 1=官方旗舰 2=创意系列

    DisposableEffect(Unit) {
        coordinator.isThemeGalleryPresented = true
        onDispose { coordinator.isThemeGalleryPresented = false }
    }

    val themes = remember(filterIndex) {
        when (filterIndex) {
            1 -> HUDThemeStyle.entries.filter { !it.isCreativeSeries }
            2 -> HUDThemeStyle.entries.filter { it.isCreativeSeries }
            else -> HUDThemeStyle.entries
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("仪表主题库（${HUDThemeStyle.entries.size} 套）", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            // 吸顶实时 16:9 预览区
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                tonalElevation = 2.dp,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    val ratio = ui.settings.screenSize.pixelWidth.toFloat() / ui.settings.screenSize.pixelHeight.toFloat()
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .aspectRatio(ratio)
                            .clip(RoundedCornerShape(16.dp))
                            .background(Color.Black),
                        contentAlignment = Alignment.Center
                    ) {
                        val bmp = previewBmp
                        if (bmp != null) {
                            Image(
                                bitmap = bmp.asImageBitmap(),
                                contentDescription = "主题实时预览",
                                modifier = Modifier.fillMaxSize(),
                                contentScale = ContentScale.Fit
                            )
                        }
                    }

                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        HUDAppearanceMode.entries.forEachIndexed { idx, mode ->
                            SegmentedButton(
                                selected = ui.settings.hudAppearanceMode == mode,
                                onClick = { coordinator.updateSettings { it.copy(hudAppearanceMode = mode) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, HUDAppearanceMode.entries.size)
                            ) {
                                Text(mode.title, style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }

                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        HUDNavWindowMode.entries.forEachIndexed { idx, mode ->
                            SegmentedButton(
                                selected = ui.settings.navWindowMode == mode,
                                onClick = { coordinator.updateSettings { it.copy(navWindowMode = mode) } },
                                shape = SegmentedButtonDefaults.itemShape(idx, HUDNavWindowMode.entries.size)
                            ) {
                                Text(mode.shortTitle, style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }

                    val officialCount = HUDThemeStyle.entries.count { !it.isCreativeSeries }
                    val creativeCount = HUDThemeStyle.entries.count { it.isCreativeSeries }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf("全部 (${HUDThemeStyle.entries.size})", "官方旗舰 ($officialCount)", "创意系列 ($creativeCount)").forEachIndexed { idx, label ->
                            FilterChip(
                                selected = filterIndex == idx,
                                onClick = { filterIndex = idx },
                                label = { Text(label) }
                            )
                        }
                    }
                }
            }

            LazyVerticalGrid(
                columns = GridCells.Fixed(2),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.weight(1f)
            ) {
                items(themes, key = { it.rawValue }) { theme ->
                    val selected = ui.settings.themeStyle == theme
                    val accent = Color(theme.accentHex)
                    Surface(
                        onClick = { coordinator.updateSettings { it.copy(themeStyle = theme) } },
                        shape = RoundedCornerShape(20.dp),
                        color = if (selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerLow,
                        border = BorderStroke(if (selected) 2.dp else 0.8.dp, if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant)
                    ) {
                        Column(
                            modifier = Modifier.padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(14.dp)
                                        .clip(CircleShape)
                                        .background(accent)
                                )
                                if (selected) {
                                    Icon(Icons.Rounded.CheckCircle, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                                } else {
                                    Text(
                                        theme.englishTag,
                                        style = MaterialTheme.typography.labelSmall,
                                        fontFamily = FontFamily.Monospace,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                            Text(theme.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                            Text(
                                theme.tagline,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}

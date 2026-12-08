// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color

/**
 * NinebotDash design tokens.
 *
 * Supports both the original low-glare dark palette and an adaptive high-contrast
 * light palette driven by [isLightMode] (synced from CustomAppTheme).
 */
object DashColors {
    var isLightMode: Boolean by mutableStateOf(false)

    // Surfaces
    val BgObsidian: Color get() = if (isLightMode) Color(0xFFF2F2F7) else Color(0xFF0B0E14)
    val CardSurface: Color get() = if (isLightMode) Color(0xFFFFFFFF) else Color(0xFF151A23)
    val CardSurfaceHigh: Color get() = if (isLightMode) Color(0xFFE9EBF0) else Color(0xFF1D2330)
    val CardBorder: Color get() = if (isLightMode) Color(0x1A000000) else Color(0x14FFFFFF)
    val Separator: Color get() = if (isLightMode) Color(0x14000000) else Color(0x12FFFFFF)

    // Brand & semantic
    val Cyan: Color get() = if (isLightMode) Color(0xFF007AFF) else Color(0xFF22D3EE)
    val CyanMuted: Color get() = if (isLightMode) Color(0x1F007AFF) else Color(0x2622D3EE)
    val Blue: Color get() = if (isLightMode) Color(0xFF2563EB) else Color(0xFF60A5FA)
    val Green: Color get() = if (isLightMode) Color(0xFF16A34A) else Color(0xFF34D399)
    val Amber: Color get() = if (isLightMode) Color(0xFFD97706) else Color(0xFFFBBF24)
    val Red: Color get() = if (isLightMode) Color(0xFFDC2626) else Color(0xFFEF4444)
    val Purple: Color get() = if (isLightMode) Color(0xFF7C3AED) else Color(0xFFA78BFA)

    // Text
    val TextPrimary: Color get() = if (isLightMode) Color(0xFF111827) else Color(0xFFF1F5F9)
    val TextSecondary: Color get() = if (isLightMode) Color(0xFF4B5563) else Color(0xFF94A3B8)
    val TextTertiary: Color get() = if (isLightMode) Color(0xFF6B7280) else Color(0xFF64748B)

    /** Foreground used on top of a filled [Cyan] surface. */
    val OnCyan: Color get() = if (isLightMode) Color(0xFFFFFFFF) else Color(0xFF04141A)
}

private val DarkScheme = darkColorScheme(
    primary = Color(0xFF22D3EE),
    onPrimary = Color(0xFF04141A),
    primaryContainer = Color(0x2622D3EE),
    onPrimaryContainer = Color(0xFF22D3EE),
    secondary = Color(0xFF60A5FA),
    background = Color(0xFF0B0E14),
    surface = Color(0xFF151A23),
    surfaceVariant = Color(0xFF1D2330),
    surfaceContainer = Color(0xFF151A23),
    surfaceContainerHigh = Color(0xFF1D2330),
    surfaceContainerLow = Color(0xFF0B0E14),
    onBackground = Color(0xFFF1F5F9),
    onSurface = Color(0xFFF1F5F9),
    onSurfaceVariant = Color(0xFF94A3B8),
    outline = Color(0x33FFFFFF),
    outlineVariant = Color(0x14FFFFFF),
    error = Color(0xFFEF4444)
)

private val LightScheme = lightColorScheme(
    primary = Color(0xFF007AFF),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFDCEBFF),
    onPrimaryContainer = Color(0xFF003266),
    secondary = Color(0xFF2563EB),
    background = Color(0xFFF2F2F7),
    surface = Color(0xFFFFFFFF),
    surfaceVariant = Color(0xFFE9EBF0),
    surfaceContainer = Color(0xFFFFFFFF),
    surfaceContainerHigh = Color(0xFFE9EBF0),
    surfaceContainerLow = Color(0xFFF2F2F7),
    onBackground = Color(0xFF111827),
    onSurface = Color(0xFF111827),
    onSurfaceVariant = Color(0xFF4B5563),
    outline = Color(0xFFD1D1D6),
    outlineVariant = Color(0x1A000000),
    error = Color(0xFFDC2626)
)

@Composable
fun NinebotDashTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (DashColors.isLightMode) LightScheme else DarkScheme,
        content = content
    )
}

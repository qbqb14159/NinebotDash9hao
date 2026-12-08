// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import com.zyfzsi.ninebotdash.custom.CustomColorSchemePreference
import com.zyfzsi.ninebotdash.ui.DashColors

private val CustomLightColors = lightColorScheme(
    primary = Color(0xFF007AFF),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFDCEBFF),
    onPrimaryContainer = Color(0xFF003266),
    secondary = Color(0xFF5856D6),
    onSecondary = Color.White,
    tertiary = Color(0xFF34C759),
    background = Color(0xFFF2F2F7),
    onBackground = Color(0xFF1C1C1E),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF1C1C1E),
    surfaceVariant = Color(0xFFE5E5EA),
    onSurfaceVariant = Color(0xFF636366),
    outline = Color(0xFFD1D1D6),
    error = Color(0xFFFF3B30),
    onError = Color.White
)

private val CustomDarkColors = darkColorScheme(
    primary = Color(0xFF0A84FF),
    onPrimary = Color.White,
    primaryContainer = Color(0xFF003B73),
    onPrimaryContainer = Color(0xFFD6E9FF),
    secondary = Color(0xFF5E5CE6),
    onSecondary = Color.White,
    tertiary = Color(0xFF30D158),
    background = Color(0xFF0B0D12),
    onBackground = Color(0xFFF5F7FA),
    surface = Color(0xFF161A23),
    onSurface = Color(0xFFF5F7FA),
    surfaceVariant = Color(0xFF232936),
    onSurfaceVariant = Color(0xFF9BA4B5),
    outline = Color(0xFF2F3748),
    error = Color(0xFFFF453A),
    onError = Color.White
)

@Composable
fun CustomAppTheme(
    preference: CustomColorSchemePreference,
    content: @Composable () -> Unit
) {
    val darkTheme = when (preference) {
        CustomColorSchemePreference.SYSTEM -> isSystemInDarkTheme()
        CustomColorSchemePreference.LIGHT -> false
        CustomColorSchemePreference.DARK -> true
    }
    DashColors.isLightMode = !darkTheme
    MaterialTheme(
        colorScheme = if (darkTheme) CustomDarkColors else CustomLightColors,
        content = content
    )
}

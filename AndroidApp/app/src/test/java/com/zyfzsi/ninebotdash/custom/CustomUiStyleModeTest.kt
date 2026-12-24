// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertEquals
import org.junit.Test

class CustomUiStyleModeTest {

    @Test
    fun `fromRaw defaults to LIQUID_GLASS for null and unknown values`() {
        assertEquals(CustomUiStyleMode.LIQUID_GLASS, CustomUiStyleMode.fromRaw(null))
        assertEquals(CustomUiStyleMode.LIQUID_GLASS, CustomUiStyleMode.fromRaw(""))
        assertEquals(CustomUiStyleMode.LIQUID_GLASS, CustomUiStyleMode.fromRaw("invalid_mode"))
        assertEquals(CustomUiStyleMode.LIQUID_GLASS, CustomUiStyleMode.fromRaw("LIQUID_GLASS"))
    }

    @Test
    fun `fromRaw round trips all enum entries`() {
        CustomUiStyleMode.entries.forEach { mode ->
            assertEquals(mode, CustomUiStyleMode.fromRaw(mode.rawValue))
        }
    }

    @Test
    fun `default CustomFeatureUiState enables LIQUID_GLASS`() {
        val state = CustomFeatureUiState()
        assertEquals(CustomUiStyleMode.LIQUID_GLASS, state.uiStyleMode)
        assertEquals(false, state.liquidGlassSolidDockEnabled)
    }
}

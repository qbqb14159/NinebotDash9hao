// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.graphics.RenderEffect
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.zyfzsi.ninebotdash.custom.CustomUiStyleMode
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 1:1 移植自 FlClash (`chen08209/prism_ui/shaders/liquid_glass.frag`) 的核心光学着色器（AGSL, API 33+）：
 * - 正 `refraction`（如底栏 56dp / 按钮 48dp）：圆弧倒角曲线，中心平整、边缘急剧内弯并拉出镜面折射感；
 * - 负 `refraction`（如悬浮透镜气泡 -4.5dp）：凸起光学透镜，向外折射放大下方内容；
 * - 沿法线镜像方向分离 R/B 通道实现光学色散（`dispersion`）；
 * - 提升透射背景饱和度与亮度（`saturation` / `brightness`），避免白玻璃下发灰；
 * - 顶部/底部方向性镜面高光（`normal.y^2`）+ 两端立体微暗（`endShade`）+ 0.67dp 极细压暗轮廓线（`hairline`）。
 */
private const val LIQUID_GLASS_PRISM_AGSL = """
uniform shader content;
uniform float2 resolution;
uniform float density;
uniform float cornerRadius;
uniform float bevelDp;
uniform float refractionDp;
uniform float saturation;
uniform float brightness;
uniform float4 tintColor;
uniform float3 groundColor;
uniform float rimStrength;
uniform float rimWidthDp;
uniform float endShade;
uniform float dispersionDp;
uniform float hairlineStrength;
uniform float2 glowCenter;
uniform float glowStrength;
uniform float glowReachPx;

float roundedBoxDistance(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + float2(r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float2 roundedBoxNormal(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + float2(r);
    float2 n;
    if (q.x > 0.0 && q.y > 0.0) {
        n = normalize(q);
    } else if (q.x > q.y) {
        n = float2(1.0, 0.0);
    } else {
        n = float2(0.0, 1.0);
    }
    return n * float2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
}

half4 main(float2 fragCoord) {
    float2 halfSize = max(resolution * 0.5, float2(1.0));
    float halfMinor = min(halfSize.x, halfSize.y);
    float r = clamp(cornerRadius, 1.0, halfMinor);
    float2 centered = fragCoord - halfSize;

    float d = roundedBoxDistance(centered, halfSize, r);
    float inset = max(-d, 0.0);
    float2 normal = roundedBoxNormal(centered, halfSize, r);

    float pxPerDp = max(density, 1.0);
    float insetDp = inset / pxPerDp;
    float halfMinorDp = halfMinor / pxPerDp;

    float bevel = max(min(bevelDp, halfMinorDp * 0.5), 0.001);
    float rise = 1.0 - clamp(insetDp / bevel, 0.0, 1.0);

    bool isLens = refractionDp < 0.0;
    float2 shiftDp = float2(0.0);
    if (isLens) {
        shiftDp = normal * (-refractionDp)
            * smoothstep(0.0, bevel, insetDp)
            * (1.0 - smoothstep(bevel, halfMinorDp, insetDp));
    } else {
        float depth = min(refractionDp, halfMinorDp) * (1.0 - sqrt(max(1.0 - rise * rise, 0.0)));
        shiftDp = -normal * depth;
    }

    float2 maxCoord = max(resolution - float2(1.0), float2(1.0));
    float2 samplePos = clamp(fragCoord + shiftDp * pxPerDp, float2(0.0), maxCoord);
    half4 base = content.eval(samplePos);

    if (dispersionDp > 0.0 && insetDp < 10.0) {
        float partScale = (0.6 + 0.4 * abs(normal.y) * max(1.0 - insetDp / 7.0, 0.0))
            * (1.0 - smoothstep(7.0, 10.0, insetDp));
        float2 partPx = float2(normal.y, normal.x) * (0.5 * dispersionDp * partScale * pxPerDp);
        half4 colR = content.eval(clamp(samplePos + partPx, float2(0.0), maxCoord));
        half4 colB = content.eval(clamp(samplePos - partPx, float2(0.0), maxCoord));
        base = half4(colR.r, base.g, colB.b, max(base.a, max(colR.a, colB.a)));
    }

    half3 groundRgb = half3(groundColor);
    half3 sampleRgb = base.rgb + groundRgb * (1.0 - base.a);
    half luma = dot(sampleRgb, half3(0.2126, 0.7152, 0.0722));
    half3 rgb = clamp(mix(half3(luma), sampleRgb, half(saturation)) * half(brightness), half3(0.0), half3(1.0));

    if (endShade > 0.0) {
        rgb *= half(1.0 - endShade * abs(normal.x) * exp(-insetDp / 3.0));
    }

    half cover = half(tintColor.a);
    half3 glass = rgb * (1.0 - cover) + half3(tintColor.rgb) * cover;

    // 顶部/底部方向性高光（kLine = 0.67dp, kRimTail = 4.5dp）
    float kLineDp = 0.67;
    float withinDp = max(insetDp - kLineDp, 0.0);
    float facing;
    if (isLens) {
        facing = smoothstep(0.65, 0.95, abs(normal.y));
    } else {
        float ny2 = normal.y * normal.y;
        facing = ny2;
    }
    float band = clamp(1.0 - withinDp / max(rimWidthDp, 0.001), 0.0, 1.0);
    float tail = clamp(1.0 - withinDp / 4.5, 0.0, 1.0);
    float shine = min(rimStrength * facing * mix(band, tail, 0.22), 1.0);
    glass += (half3(1.0) - half(0.65) * glass) * half(shine);

    // 0.67dp 极细暗线（替代死板硬边框）
    float linePx = kLineDp * pxPerDp;
    float lineAlpha = clamp((linePx - inset) + 0.5, 0.0, 1.0);
    if (hairlineStrength > 0.0 && lineAlpha > 0.0) {
        half4 under = content.eval(clamp(fragCoord, float2(0.0), maxCoord));
        half3 underRgb = under.rgb + groundRgb * (1.0 - under.a);
        half3 darkLine = max(underRgb - half3(0.298), half3(0.22) * underRgb);
        glass = mix(glass, mix(underRgb, darkLine, half(hairlineStrength)), half(lineAlpha));
    }

    // 触控高斯光晕
    if (glowStrength > 0.0) {
        float2 toGlow = fragCoord - glowCenter;
        float reach2 = max(glowReachPx * glowReachPx, 1.0);
        float glow = glowStrength * exp(-dot(toGlow, toGlow) / reach2);
        glass += half3(glow);
    }

    return half4(clamp(glass, half3(0.0), half3(1.0)), 1.0);
}
"""

/**
 * 对应 `prism_ui` 的三类光学玻璃预设参数。
 */
data class PrismGlassPreset(
    val tintColor: Color,
    val blurDp: Float,
    val bevelDp: Float,
    val refractionDp: Float,
    val saturation: Float,
    val brightness: Float,
    val rimStrength: Float,
    val rimWidthDp: Float,
    val endShade: Float,
    val dispersionDp: Float,
    val hairlineStrength: Float,
    val liteAlpha: Float
) {
    companion object {
        /** 悬浮底栏胶囊：清澈水晶玻璃（零磨砂，克制边缘折射避免文字拉成黑杠） */
        fun dock(isDark: Boolean): PrismGlassPreset = if (isDark) {
            PrismGlassPreset(
                tintColor = Color(0x66161B24),
                blurDp = 0f,
                bevelDp = 12f,
                refractionDp = 9f,
                saturation = 1.35f,
                brightness = 1.06f,
                rimStrength = 0.34f,
                rimWidthDp = 1.2f,
                endShade = 0.02f,
                dispersionDp = 0.8f,
                hairlineStrength = 0.08f,
                liteAlpha = 0.94f
            )
        } else {
            PrismGlassPreset(
                tintColor = Color(0x78FFFFFF),
                blurDp = 0f,
                bevelDp = 12f,
                refractionDp = 8.5f,
                saturation = 1.35f,
                brightness = 1.02f,
                rimStrength = 0.46f,
                rimWidthDp = 1.25f,
                endShade = 0.015f,
                dispersionDp = 0.7f,
                hairlineStrength = 0.08f,
                liteAlpha = 0.96f
            )
        }

        /** 顶栏独立圆形/胶囊按钮：清澈水晶玻璃 */
        fun button(isDark: Boolean): PrismGlassPreset = if (isDark) {
            PrismGlassPreset(
                tintColor = Color(0x6E1B222E),
                blurDp = 0f,
                bevelDp = 10f,
                refractionDp = 7.5f,
                saturation = 1.35f,
                brightness = 1.06f,
                rimStrength = 0.30f,
                rimWidthDp = 1.1f,
                endShade = 0f,
                dispersionDp = 0.6f,
                hairlineStrength = 0.08f,
                liteAlpha = 0.94f
            )
        } else {
            PrismGlassPreset(
                tintColor = Color(0x7EFFFFFF),
                blurDp = 0f,
                bevelDp = 10f,
                refractionDp = 7.5f,
                saturation = 1.35f,
                brightness = 1.02f,
                rimStrength = 0.42f,
                rimWidthDp = 1.15f,
                endShade = 0f,
                dispersionDp = 0.6f,
                hairlineStrength = 0.08f,
                liteAlpha = 0.96f
            )
        }

        /** 拖拽/抬起时的清澈凸起透镜气泡 */
        fun lens(isDark: Boolean): PrismGlassPreset = if (isDark) {
            PrismGlassPreset(
                tintColor = Color(0x1EFFFFFF),
                blurDp = 0f,
                bevelDp = 6.0f,
                refractionDp = -4.2f,
                saturation = 1.15f,
                brightness = 1.22f,
                rimStrength = 0.32f,
                rimWidthDp = 1.1f,
                endShade = 0.025f,
                dispersionDp = 3.2f,
                hairlineStrength = 0.12f,
                liteAlpha = 0.22f
            )
        } else {
            PrismGlassPreset(
                tintColor = Color(0x20FFFFFF),
                blurDp = 0f,
                bevelDp = 6.0f,
                refractionDp = -4.2f,
                saturation = 1.12f,
                brightness = 1.03f,
                rimStrength = 0.52f,
                rimWidthDp = 1.15f,
                endShade = 0.02f,
                dispersionDp = 3.2f,
                hairlineStrength = 0.12f,
                liteAlpha = 0.26f
            )
        }
    }
}

/**
 * 液态玻璃背景采集状态：
 * 持有背景层的 [GraphicsLayer] 及其窗口坐标，供前景悬浮胶囊反向平移采样，避免递归绘制。
 */
@Stable
class LiquidGlassBackdropState internal constructor(
    val graphicsLayer: GraphicsLayer
) {
    var containerWindowPosition by mutableStateOf(Offset.Zero)
    var containerSize by mutableStateOf(IntSize.Zero)
}

@Composable
fun rememberLiquidGlassBackdropState(): LiquidGlassBackdropState {
    val graphicsLayer = rememberGraphicsLayer()
    return remember(graphicsLayer) { LiquidGlassBackdropState(graphicsLayer) }
}

/**
 * 背景采集容器：
 * - [enabled] 为 true（液态玻璃 / 轻量玻璃）时将子树录制到 [state.graphicsLayer] 并正常渲染
 * - [enabled] 为 false（安卓原生）时直接渲染子树，零额外开销
 */
@Composable
fun LiquidGlassBackdropContainer(
    state: LiquidGlassBackdropState,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    backdropColor: Color = MaterialTheme.colorScheme.background,
    content: @Composable () -> Unit
) {
    Box(
        modifier = modifier
            .onGloballyPositioned { coords ->
                state.containerWindowPosition = coords.positionInWindow()
                state.containerSize = coords.size
            }
            .then(
                if (enabled) {
                    Modifier.drawWithContent {
                        state.graphicsLayer.record {
                            drawRect(color = backdropColor)
                            this@drawWithContent.drawContent()
                        }
                        drawLayer(state.graphicsLayer)
                    }
                } else {
                    Modifier
                }
            )
    ) {
        content()
    }
}

/**
 * 返回当前设备在指定 UI 风格下的简洁能力说明（供设置页展示）。
 */
fun liquidGlassCapabilityHint(
    mode: CustomUiStyleMode,
    sdkInt: Int = Build.VERSION.SDK_INT
): String = when (mode) {
    CustomUiStyleMode.MATERIAL_ANDROID -> "已切换为标准 Material 3 实色顶栏与底栏。"
    CustomUiStyleMode.FROSTED_LITE -> "已启用无磨砂纯色悬浮胶囊（低功耗、高对比度）。"
    CustomUiStyleMode.LIQUID_GLASS -> when {
        sdkInt >= Build.VERSION_CODES.TIRAMISU -> "当前系统（API $sdkInt）已启用清澈光学折射玻璃。"
        else -> "当前系统（API $sdkInt）不支持 AGSL 折射，已自动切换为纯色悬浮胶囊。"
    }
}

/**
 * 3 档自适应液态玻璃表面修饰符：
 * - API 33+ 且 [mode] == [CustomUiStyleMode.LIQUID_GLASS]：完整执行 prism_ui 光学 AGSL 着色器
 *   （支持正值边缘折射与负值凸起透镜、RGB 色散、饱和度提升、方向性高光与 0.67dp 细暗线）；
 * - API 31+ 且 [mode] == [CustomUiStyleMode.FROSTED_LITE]（或 API 31–32 自动降级）：硬件实时模糊 + 柔和玻璃高光；
 * - API 26–30 降级：高对比度半透明染色 + 柔和阴影。
 */
@Composable
fun Modifier.liquidGlassSurface(
    backdropState: LiquidGlassBackdropState?,
    mode: CustomUiStyleMode,
    preset: PrismGlassPreset,
    shape: Shape = CircleShape,
    cornerRadius: Dp = 31.dp,
    elevation: Dp = 10.dp,
    isDark: Boolean = MaterialTheme.colorScheme.background.luminance() < 0.5f,
    glowCenter: Offset = Offset.Zero,
    glowStrength: Float = 0f,
    overlayBackdropState: LiquidGlassBackdropState? = null,
    customGroundColor: Color? = null
): Modifier {
    val surfaceLayer = rememberGraphicsLayer()
    var windowPos by remember { mutableStateOf(Offset.Zero) }
    var surfaceSize by remember { mutableStateOf(IntSize.Zero) }
    val density = LocalDensity.current
    val densityVal = density.density
    val cornerRadiusPx = with(density) { cornerRadius.toPx() }
    val glowReachPx = with(density) { 42.dp.toPx() }
    val groundColor = customGroundColor ?: if (isDark) Color(0xFF1A202C) else Color(0xFFF5F6FA)

    val shaderHolder = remember(mode) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            mode == CustomUiStyleMode.LIQUID_GLASS
        ) {
            runCatching { RuntimeShader(LIQUID_GLASS_PRISM_AGSL) }.getOrNull()
        } else {
            null
        }
    }

    val useAgslShader = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
        mode == CustomUiStyleMode.LIQUID_GLASS &&
        shaderHolder != null &&
        backdropState != null

    val shadowColor = if (isDark) {
        Color.Black.copy(alpha = 0.42f)
    } else {
        Color(0xFF1A2233).copy(alpha = 0.085f)
    }

    val fallbackBorderBrush = if (isDark) {
        Brush.verticalGradient(
            colors = listOf(
                Color.White.copy(alpha = 0.28f),
                Color.White.copy(alpha = 0.08f),
                Color.White.copy(alpha = 0.14f)
            )
        )
    } else {
        Brush.verticalGradient(
            colors = listOf(
                Color.White.copy(alpha = 0.90f),
                Color.White.copy(alpha = 0.25f),
                Color.Black.copy(alpha = 0.08f)
            )
        )
    }

    return this
        .shadow(
            elevation = elevation,
            shape = shape,
            ambientColor = shadowColor,
            spotColor = shadowColor
        )
        .onGloballyPositioned { coords ->
            windowPos = coords.positionInWindow()
            surfaceSize = coords.size
        }
        .clip(shape)
        .drawWithContent {
            val effectiveRadius = minOf(
                cornerRadiusPx,
                minOf(size.width, size.height) * 0.5f
            )
            val roundRectPath = Path().apply {
                addRoundRect(
                    RoundRect(
                        left = 0f,
                        top = 0f,
                        right = size.width,
                        bottom = size.height,
                        cornerRadius = CornerRadius(effectiveRadius, effectiveRadius)
                    )
                )
            }

            var renderedWithAgsl = false
            if (useAgslShader &&
                backdropState.containerSize.width > 0 &&
                backdropState.containerSize.height > 0 &&
                surfaceSize.width > 0 &&
                surfaceSize.height > 0
            ) {
                val offsetInContainer = windowPos - backdropState.containerWindowPosition
                val nativeEffect = createPrismRenderEffect(
                    shader = shaderHolder,
                    preset = preset,
                    groundColor = groundColor,
                    width = size.width,
                    height = size.height,
                    density = densityVal,
                    cornerRadiusPx = effectiveRadius,
                    glowCenter = glowCenter,
                    glowStrength = glowStrength,
                    glowReachPx = glowReachPx
                )
                if (nativeEffect != null) {
                    renderedWithAgsl = true
                    surfaceLayer.renderEffect = nativeEffect.asComposeRenderEffect()
                    surfaceLayer.record {
                        drawRect(color = groundColor)
                        translate(
                            left = -offsetInContainer.x,
                            top = -offsetInContainer.y
                        ) {
                            drawLayer(backdropState.graphicsLayer)
                        }
                        if (overlayBackdropState != null &&
                            overlayBackdropState.containerSize.width > 0 &&
                            overlayBackdropState.containerSize.height > 0
                        ) {
                            val overlayOffset = windowPos - overlayBackdropState.containerWindowPosition
                            translate(
                                left = -overlayOffset.x,
                                top = -overlayOffset.y
                            ) {
                                drawLayer(overlayBackdropState.graphicsLayer)
                            }
                        }
                    }
                    clipPath(roundRectPath) {
                        drawLayer(surfaceLayer)
                    }
                }
            }

            if (!renderedWithAgsl) {
                val solidBg = if (isDark) Color(0xFF1A202C) else Color(0xFFFFFFFF)
                drawRoundRect(
                    color = solidBg.copy(alpha = preset.liteAlpha),
                    cornerRadius = CornerRadius(effectiveRadius, effectiveRadius)
                )
                val strokeWidthPx = 0.8.dp.toPx()
                drawRoundRect(
                    brush = fallbackBorderBrush,
                    topLeft = Offset(strokeWidthPx * 0.5f, strokeWidthPx * 0.5f),
                    size = Size(
                        width = (size.width - strokeWidthPx).coerceAtLeast(0f),
                        height = (size.height - strokeWidthPx).coerceAtLeast(0f)
                    ),
                    cornerRadius = CornerRadius(
                        (effectiveRadius - strokeWidthPx * 0.5f).coerceAtLeast(0f),
                        (effectiveRadius - strokeWidthPx * 0.5f).coerceAtLeast(0f)
                    ),
                    style = Stroke(width = strokeWidthPx)
                )
            }

            drawContent()
        }
}

private fun createHardwareBlurEffect(blurRadiusPx: Float): RenderEffect? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || blurRadiusPx <= 0.5f) return null
    return runCatching {
        RenderEffect.createBlurEffect(blurRadiusPx, blurRadiusPx, Shader.TileMode.CLAMP)
    }.getOrNull()
}

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private fun createPrismRenderEffect(
    shader: RuntimeShader,
    preset: PrismGlassPreset,
    groundColor: Color,
    width: Float,
    height: Float,
    density: Float,
    cornerRadiusPx: Float,
    glowCenter: Offset,
    glowStrength: Float,
    glowReachPx: Float
): RenderEffect? = runCatching {
    shader.setFloatUniform("resolution", width.coerceAtLeast(1f), height.coerceAtLeast(1f))
    shader.setFloatUniform("density", density.coerceAtLeast(1f))
    shader.setFloatUniform("cornerRadius", cornerRadiusPx.coerceAtLeast(1f))
    shader.setFloatUniform("bevelDp", preset.bevelDp)
    shader.setFloatUniform("refractionDp", preset.refractionDp)
    shader.setFloatUniform("saturation", preset.saturation)
    shader.setFloatUniform("brightness", preset.brightness)
    shader.setFloatUniform(
        "tintColor",
        preset.tintColor.red,
        preset.tintColor.green,
        preset.tintColor.blue,
        preset.tintColor.alpha
    )
    shader.setFloatUniform(
        "groundColor",
        groundColor.red,
        groundColor.green,
        groundColor.blue
    )
    shader.setFloatUniform("rimStrength", preset.rimStrength)
    shader.setFloatUniform("rimWidthDp", preset.rimWidthDp)
    shader.setFloatUniform("endShade", preset.endShade)
    shader.setFloatUniform("dispersionDp", preset.dispersionDp)
    shader.setFloatUniform("hairlineStrength", preset.hairlineStrength)
    shader.setFloatUniform("glowCenter", glowCenter.x, glowCenter.y)
    shader.setFloatUniform("glowStrength", glowStrength)
    shader.setFloatUniform("glowReachPx", glowReachPx)

    val refractionEffect = RenderEffect.createRuntimeShaderEffect(shader, "content")
    val blurPx = preset.blurDp * density
    if (blurPx > 0.5f) {
        val blurEffect = RenderEffect.createBlurEffect(blurPx, blurPx, Shader.TileMode.CLAMP)
        RenderEffect.createChainEffect(refractionEffect, blurEffect)
    } else {
        refractionEffect
    }
}.getOrNull()

/**
 * 顶栏（对标 FlClash / iCost）：
 * - 顶部平滑渐变护幕完整覆盖状态栏，彻底避免滚动内容与状态栏时间/信号叠字；
 * - 左侧干净无框大标题，不再用白色药丸遮挡；
 * - 右侧操作按钮收拢进清澈低模糊玻璃圆胶囊。
 */
@Composable
fun LiquidGlassTopBar(
    title: String,
    backdropState: LiquidGlassBackdropState?,
    mode: CustomUiStyleMode,
    modifier: Modifier = Modifier,
    actions: @Composable (RowScope.() -> Unit)? = null
) {
    val bgColor = MaterialTheme.colorScheme.background
    val isDark = bgColor.luminance() < 0.5f
    val buttonPreset = remember(isDark) { PrismGlassPreset.button(isDark) }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .background(
                Brush.verticalGradient(
                    0.0f to bgColor,
                    0.58f to bgColor.copy(alpha = 0.94f),
                    0.82f to bgColor.copy(alpha = 0.68f),
                    1.0f to Color.Transparent
                )
            )
            .statusBarsPadding()
            .padding(start = 20.dp, end = 16.dp, top = 8.dp, bottom = 14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = title,
                fontWeight = FontWeight.Bold,
                fontSize = 26.sp,
                letterSpacing = (-0.4).sp,
                color = MaterialTheme.colorScheme.onBackground,
                maxLines = 1
            )

            if (actions != null) {
                Row(
                    modifier = Modifier
                        .liquidGlassSurface(
                            backdropState = backdropState,
                            mode = mode,
                            preset = buttonPreset,
                            shape = CircleShape,
                            cornerRadius = 22.dp,
                            elevation = 8.dp,
                            isDark = isDark
                        )
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    content = actions
                )
            }
        }
    }
}

data class LiquidGlassNavItem(
    val label: String,
    val icon: ImageVector
)

/**
 * 悬浮液态玻璃底栏（1:1 对标 FlClash `NavigationDock`）：
 * - 外层保留 8dp 溢出空间，允许拖拽/按下时液态透镜气泡微微膨出底栏边缘；
 * - 支持点击与手指横向拖动跟手滑动，带果冻拉伸/挤压形变与弹簧吸附；
 * - 静止态为低调清透的微灰高亮胶囊；抬起/拖动时切换为清澈凸起透镜（零模糊 + 负折射 + 6.5dp 色散）。
 */
@Composable
fun LiquidGlassBottomBar(
    items: List<LiquidGlassNavItem>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    backdropState: LiquidGlassBackdropState?,
    mode: CustomUiStyleMode,
    modifier: Modifier = Modifier,
    solidDockBackground: Boolean = false
) {
    val isDark = MaterialTheme.colorScheme.background.luminance() < 0.5f
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    val itemCount = items.size.coerceAtLeast(1)
    val safeIndex = selectedIndex.coerceIn(0, itemCount - 1)
    val currentSelectedIndex by rememberUpdatedState(safeIndex)
    val currentOnSelect by rememberUpdatedState(onSelect)

    val dockPreset = remember(isDark, solidDockBackground) {
        val base = PrismGlassPreset.dock(isDark)
        if (solidDockBackground) {
            val solidColor = if (isDark) Color(0xFF1A202C) else Color(0xFFFFFFFF)
            base.copy(tintColor = solidColor.copy(alpha = base.liteAlpha))
        } else {
            base
        }
    }
    val lensPreset = remember(isDark, solidDockBackground) {
        val base = PrismGlassPreset.lens(isDark)
        if (solidDockBackground) {
            base.copy(
                tintColor = if (isDark) Color(0x1CFFFFFF) else Color(0x24FFFFFF),
                dispersionDp = 2.2f,
                hairlineStrength = 0.08f
            )
        } else {
            base
        }
    }
    val solidDockBackdropState = rememberLiquidGlassBackdropState()

    val indicatorPos = remember { Animatable(safeIndex.toFloat()) }
    var isInteracting by remember { mutableStateOf(false) }
    var dragVelocityNorm by remember { mutableFloatStateOf(0f) }
    var touchPointInDock by remember { mutableStateOf(Offset.Zero) }

    LaunchedEffect(safeIndex, isInteracting) {
        if (!isInteracting) {
            indicatorPos.animateTo(
                targetValue = safeIndex.toFloat(),
                animationSpec = spring(
                    dampingRatio = 0.72f,
                    stiffness = 380f
                )
            )
        }
    }

    val lift by animateFloatAsState(
        targetValue = if (isInteracting) 1f else 0f,
        animationSpec = spring(
            dampingRatio = 0.62f,
            stiffness = 340f
        ),
        label = "prism_dock_lift"
    )

    val jellyStretch by animateFloatAsState(
        targetValue = if (isInteracting) (abs(dragVelocityNorm) * 0.18f).coerceAtMost(0.18f) else 0f,
        animationSpec = spring(
            dampingRatio = 0.45f,
            stiffness = 220f
        ),
        label = "prism_dock_jelly"
    )

    val glowStrength by animateFloatAsState(
        targetValue = if (isInteracting) 0.06f else 0f,
        animationSpec = spring(stiffness = Spring.StiffnessMediumLow),
        label = "prism_dock_glow"
    )

    val barHeight = 62.dp
    val overflowRoom = 8.dp
    val barPadding = 4.dp
    val barShape = RoundedCornerShape(31.dp)

    Box(
        modifier = modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxWidth()
                .height(barHeight + overflowRoom * 2)
                .pointerInput(itemCount) {
                    val barPadPx = with(density) { barPadding.toPx() }
                    val innerWidth = (size.width - barPadPx * 2).coerceAtLeast(1f)
                    val cellWidth = innerWidth / itemCount
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        isInteracting = true
                        touchPointInDock = Offset(
                            x = down.position.x,
                            y = down.position.y - with(density) { overflowRoom.toPx() }
                        )
                        val downIndex = ((down.position.x - barPadPx) / cellWidth)
                            .toInt()
                            .coerceIn(0, itemCount - 1)
                        var targetIndex = downIndex
                        var dragged = false
                        var totalDragPx = 0f

                        scope.launch {
                            indicatorPos.animateTo(
                                targetValue = downIndex.toFloat(),
                                animationSpec = spring(dampingRatio = 0.82f, stiffness = 750f)
                            )
                        }

                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                break
                            }
                            val deltaX = change.positionChange().x
                            totalDragPx += abs(deltaX)
                            if (totalDragPx > with(density) { 8.dp.toPx() }) {
                                dragged = true
                            }
                            touchPointInDock = Offset(
                                x = change.position.x,
                                y = change.position.y - with(density) { overflowRoom.toPx() }
                            )
                            if (dragged) {
                                dragVelocityNorm = (deltaX / cellWidth.coerceAtLeast(1f)).coerceIn(-1.5f, 1.5f)
                                val rawPos = ((change.position.x - barPadPx) / cellWidth - 0.5f)
                                    .coerceIn(-0.18f, (itemCount - 1) + 0.18f)
                                scope.launch { indicatorPos.snapTo(rawPos) }
                                val snapped = rawPos.roundToInt().coerceIn(0, itemCount - 1)
                                if (snapped != targetIndex) {
                                    targetIndex = snapped
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                }
                                change.consume()
                            } else {
                                targetIndex = ((change.position.x - barPadPx) / cellWidth)
                                    .toInt()
                                    .coerceIn(0, itemCount - 1)
                            }
                        }

                        isInteracting = false
                        dragVelocityNorm = 0f
                        val finalIndex = targetIndex.coerceIn(0, itemCount - 1)
                        if (finalIndex != currentSelectedIndex) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            currentOnSelect(finalIndex)
                        }
                        scope.launch {
                            indicatorPos.animateTo(
                                targetValue = finalIndex.toFloat(),
                                animationSpec = spring(dampingRatio = 0.68f, stiffness = 360f)
                            )
                        }
                    }
                }
        ) {
            val totalWidthPx = with(density) { maxWidth.toPx() }
            val barPadPx = with(density) { barPadding.toPx() }
            val barHeightPx = with(density) { barHeight.toPx() }
            val overflowPx = with(density) { overflowRoom.toPx() }
            val innerWidthPx = (totalWidthPx - barPadPx * 2).coerceAtLeast(1f)
            val cellWidthPx = innerWidthPx / itemCount

            val basePillWidthPx = (cellWidthPx + with(density) { 4.dp.toPx() }).coerceAtMost(innerWidthPx)
            val basePillHeightPx = barHeightPx - barPadPx * 2
            val lensGrowthPx = with(density) { 7.dp.toPx() } * 2f * lift
            val currentLensWidthPx = (basePillWidthPx + lensGrowthPx) * (1f + jellyStretch)
            val currentLensHeightPx = (basePillHeightPx + lensGrowthPx) * (1f - jellyStretch * 0.85f)
            val centerXPx = barPadPx + (indicatorPos.value + 0.5f) * cellWidthPx
            val lensLeftPx = (centerXPx - currentLensWidthPx * 0.5f)
                .coerceIn(0f, (totalWidthPx - currentLensWidthPx).coerceAtLeast(0f))
            val lensTopPx = overflowPx + (barHeightPx - currentLensHeightPx) * 0.5f
            val restingAlpha = (1f - lift).coerceIn(0f, 1f)

            val renderDockItemsRow: @Composable () -> Unit = {
                Row(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = barPadding),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    items.forEachIndexed { index, item ->
                        val distance = abs(indicatorPos.value - index).coerceIn(0f, 1f)
                        val focus = 1f - distance
                        val isActive = focus > 0.5f
                        val magnify = if (solidDockBackground) 1f + 0.08f * focus * lift else 1f + 0.14f * focus * lift

                        val activeTint = MaterialTheme.colorScheme.primary
                        val inactiveTint = if (isDark) {
                            Color.White.copy(alpha = 0.72f)
                        } else {
                            Color(0xFF2C2C2E).copy(alpha = 0.76f)
                        }
                        val contentColor by animateColorAsState(
                            targetValue = if (isActive) activeTint else inactiveTint,
                            label = "prism_dock_item_color"
                        )

                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .graphicsLayer {
                                    scaleX = magnify
                                    scaleY = magnify
                                },
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center
                        ) {
                            Icon(
                                imageVector = item.icon,
                                contentDescription = item.label,
                                tint = contentColor,
                                modifier = Modifier.size(25.dp)
                            )
                            Spacer(Modifier.height(1.dp))
                            Text(
                                text = item.label,
                                fontSize = 10.sp,
                                lineHeight = 12.sp,
                                fontWeight = if (isActive) FontWeight.SemiBold else FontWeight.Medium,
                                color = contentColor,
                                maxLines = 1
                            )
                        }
                    }
                }
            }

            if (solidDockBackground) {
                val solidBg = if (isDark) Color(0xFF1A202C) else Color(0xFFFFFFFF)
                // 白底/黑底模式：将实色底栏与图标整体录制，供上层透镜气泡直接折射底栏本身，绝不打穿透视页面底层文字
                LiquidGlassBackdropContainer(
                    state = solidDockBackdropState,
                    enabled = true,
                    backdropColor = solidBg,
                    modifier = Modifier
                        .align(Alignment.Center)
                        .fillMaxWidth()
                        .height(barHeight)
                        .liquidGlassSurface(
                            backdropState = backdropState,
                            mode = mode,
                            preset = dockPreset,
                            shape = barShape,
                            cornerRadius = 31.dp,
                            elevation = 10.dp,
                            isDark = isDark,
                            glowCenter = touchPointInDock,
                            glowStrength = glowStrength
                        )
                ) {
                    if (restingAlpha > 0.02f) {
                        val restFill = if (isDark) {
                            Color.White.copy(alpha = 0.14f * restingAlpha)
                        } else {
                            Color.Black.copy(alpha = 0.065f * restingAlpha)
                        }
                        Box(
                            modifier = Modifier
                                .offset {
                                    IntOffset(
                                        lensLeftPx.roundToInt(),
                                        (lensTopPx - overflowPx).roundToInt()
                                    )
                                }
                                .width(with(density) { currentLensWidthPx.toDp() })
                                .height(with(density) { currentLensHeightPx.toDp() })
                                .clip(CircleShape)
                                .background(restFill)
                        )
                    }
                    renderDockItemsRow()
                }

                // 透镜气泡浮于实色底栏上方：纯白/纯黑底铺底 + 仅采样实色底栏与图标（绝不吸进页面杂色、绝无黑边）
                if (lift > 0.03f) {
                    val lensWidthDp = with(density) { currentLensWidthPx.toDp() }
                    val lensHeightDp = with(density) { currentLensHeightPx.toDp() }
                    Box(
                        modifier = Modifier
                            .offset { IntOffset(lensLeftPx.roundToInt(), lensTopPx.roundToInt()) }
                            .width(lensWidthDp)
                            .height(lensHeightDp)
                            .graphicsLayer { alpha = lift }
                            .liquidGlassSurface(
                                backdropState = solidDockBackdropState,
                                mode = mode,
                                preset = lensPreset,
                                shape = CircleShape,
                                cornerRadius = lensHeightDp * 0.5f,
                                elevation = 6.dp,
                                isDark = isDark,
                                customGroundColor = solidBg
                            )
                    )
                }
            } else {
                // 透视玻璃模式：底栏与透镜共同采样页面背景
                Box(
                    modifier = Modifier
                        .align(Alignment.Center)
                        .fillMaxWidth()
                        .height(barHeight)
                        .liquidGlassSurface(
                            backdropState = backdropState,
                            mode = mode,
                            preset = dockPreset,
                            shape = barShape,
                            cornerRadius = 31.dp,
                            elevation = 10.dp,
                            isDark = isDark,
                            glowCenter = touchPointInDock,
                            glowStrength = glowStrength
                        )
                )

                if (restingAlpha > 0.02f) {
                    val restFill = if (isDark) {
                        Color.White.copy(alpha = 0.14f * restingAlpha)
                    } else {
                        Color.Black.copy(alpha = 0.065f * restingAlpha)
                    }
                    Box(
                        modifier = Modifier
                            .offset { IntOffset(lensLeftPx.roundToInt(), lensTopPx.roundToInt()) }
                            .width(with(density) { currentLensWidthPx.toDp() })
                            .height(with(density) { currentLensHeightPx.toDp() })
                            .clip(CircleShape)
                            .background(restFill)
                    )
                }

                if (lift > 0.03f) {
                    val lensWidthDp = with(density) { currentLensWidthPx.toDp() }
                    val lensHeightDp = with(density) { currentLensHeightPx.toDp() }
                    Box(
                        modifier = Modifier
                            .offset { IntOffset(lensLeftPx.roundToInt(), lensTopPx.roundToInt()) }
                            .width(lensWidthDp)
                            .height(lensHeightDp)
                            .graphicsLayer { alpha = lift }
                            .liquidGlassSurface(
                                backdropState = backdropState,
                                mode = mode,
                                preset = lensPreset,
                                shape = CircleShape,
                                cornerRadius = lensHeightDp * 0.5f,
                                elevation = 6.dp,
                                isDark = isDark
                            )
                    )
                }

                Box(
                    modifier = Modifier
                        .align(Alignment.Center)
                        .fillMaxWidth()
                        .height(barHeight)
                ) {
                    renderDockItemsRow()
                }
            }
        }
    }
}

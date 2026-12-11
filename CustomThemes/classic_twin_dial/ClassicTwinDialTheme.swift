// Copyright (c) 2026 NinebotDash9hao Contributors
// SPDX-License-Identifier: GPL-3.0-only

// @ninebot-theme
// id: classic_twin_dial
// name: 复古双盘
// shortTag: 双盘机械
// subtitle: 经典暖金对称双圆表盘 · 1.4s 满格扫表自检
// author: NinebotDash9hao
// entry: drawClassicTwinDialTheme
// reactive: true
// navigation: true
// mapBackdrop: true

private let classicTwinDialPalette = DashThemePalette(
    isDark: true,
    bgPrimary: rgba(7.0, 8.0, 11.0),
    surfaceFill: rgba(16.0, 18.0, 24.0, 0.96),
    surfaceStroke: rgba(235.0, 196.0, 112.0, 0.34),
    trackFill: rgba(255.0, 246.0, 224.0, 0.12),
    textPrimary: rgba(250.0, 244.0, 232.0),
    textSecondary: rgba(236.0, 198.0, 118.0),
    textMuted: rgba(146.0, 138.0, 124.0),
    accentPrimary: rgba(244.0, 184.0, 74.0),
    accentSecondary: rgba(232.0, 206.0, 148.0),
    accentWarn: rgba(255.0, 152.0, 48.0),
    accentDanger: rgba(232.0, 56.0, 52.0),
    accentRegen: rgba(54.0, 214.0, 148.0)
)

private func drawClassicDialRing(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    radius: Double,
    fraction: Double,
    activeColor: DashColor,
    needleColor: DashColor,
    majorTicks: Int,
    trackWidth: Double,
    drawNeedle: Bool
) {
    let startDeg = 135.0
    let sweepDeg = 270.0
    let clampedFrac = dClamp(fraction, 0.0, 1.0)

    // 表盘深色底面与暖金拉丝外圈
    canvas.fillCircle(cx: cx, cy: cy, radius: radius + trackWidth * 0.65, color: rgba(13.0, 15.0, 20.0, 0.96))
    canvas.drawArc(cx: cx, cy: cy, radius: radius + trackWidth * 0.65, startDeg: 0.0, endDeg: 360.0, color: rgba(214.0, 178.0, 108.0, 0.42), lineWidth: 2.2, cap: DashLineCap.butt)
    canvas.drawArc(cx: cx, cy: cy, radius: radius - trackWidth * 0.72, startDeg: 0.0, endDeg: 360.0, color: rgba(255.0, 244.0, 220.0, 0.10), lineWidth: 1.0, cap: DashLineCap.butt)

    // 底轨弧
    canvas.drawArc(
        cx: cx,
        cy: cy,
        radius: radius,
        startDeg: startDeg,
        endDeg: startDeg + sweepDeg,
        color: classicTwinDialPalette.trackFill,
        lineWidth: trackWidth,
        cap: DashLineCap.round
    )

    // 红线区警示弧（80% ~ 100%）
    canvas.drawArc(
        cx: cx,
        cy: cy,
        radius: radius,
        startDeg: startDeg + sweepDeg * 0.80,
        endDeg: startDeg + sweepDeg,
        color: rgba(232.0, 56.0, 52.0, 0.34),
        lineWidth: trackWidth,
        cap: DashLineCap.butt
    )

    // 激活弧
    if clampedFrac > 0.005 {
        canvas.drawArc(
            cx: cx,
            cy: cy,
            radius: radius,
            startDeg: startDeg,
            endDeg: startDeg + sweepDeg * clampedFrac,
            color: activeColor,
            lineWidth: trackWidth,
            cap: DashLineCap.round
        )
    }

    // 机械刻度线
    let totalTicks = majorTicks * 2
    for i in 0...totalTicks {
        let t = toDouble(i) / toDouble(totalTicks)
        let deg = startDeg + sweepDeg * t
        let rad = deg * DASH_PI / 180.0
        let isMajor = (i % 2 == 0)
        let rOut = radius - trackWidth * 0.52
        let rIn = rOut - (isMajor ? radius * 0.14 : radius * 0.08)
        let tickCol = t >= 0.80
            ? classicTwinDialPalette.accentDanger
            : (isMajor ? rgba(246.0, 234.0, 206.0, 0.84) : rgba(246.0, 234.0, 206.0, 0.34))
        canvas.drawLine(
            x1: cx + dCos(rad) * rIn,
            y1: cy + dSin(rad) * rIn,
            x2: cx + dCos(rad) * rOut,
            y2: cy + dSin(rad) * rOut,
            color: tickCol,
            width: isMajor ? 2.2 : 1.2,
            cap: DashLineCap.round
        )
    }

    // 外缘悬空机械指针（不穿过中心大数字）
    if drawNeedle {
        let nRad = (startDeg + sweepDeg * clampedFrac) * DASH_PI / 180.0
        let nIn = radius * 0.62
        let nOut = radius + trackWidth * 0.12
        canvas.drawLine(
            x1: cx + dCos(nRad) * nIn,
            y1: cy + dSin(nRad) * nIn,
            x2: cx + dCos(nRad) * nOut,
            y2: cy + dSin(nRad) * nOut,
            color: needleColor,
            width: 3.8,
            cap: DashLineCap.round
        )
    }
}

private var classicSweepStartTime = -1.0

func drawClassicTwinDialTheme(
    canvas: DashCanvas,
    powerFX: PowerFXState,
    reactiveFX: ReactiveThemeState,
    snapshot: TelemetrySnapshot
) {
    let ctx = beginReactiveThemeFrame(
        themeKey: "classic_twin_dial",
        canvas: canvas,
        state: reactiveFX,
        powerFX: powerFX,
        s: snapshot
    )
    let stage = resolveResponsiveStage(ctx: ctx, policy: UpperLayoutPolicy.expandHeroWhenNoNav)
    let m = ctx.metrics
    let work = stage.workRect

    // 背景
    canvas.fillRect(
        rect: DashRect(x: 0.0, y: 0.0, width: ctx.screen.width, height: ctx.screen.height),
        color: classicTwinDialPalette.bgPrimary
    )

    // 1.4s 开机满格扫表自检动画
    if classicSweepStartTime < 0.0 || ctx.now < classicSweepStartTime {
        classicSweepStartTime = ctx.now
    }
    let sweepElapsed = ctx.now - classicSweepStartTime
    let isSweeping = sweepElapsed >= 0.0 && sweepElapsed < 1.4
    let sweepFrac = isSweeping ? dSin((sweepElapsed / 1.4) * DASH_PI) : 0.0

    let realSpeedFrac = dClamp(snapshot.speedKmh / dMax(40.0, snapshot.maxScaleKmh), 0.0, 1.0)
    let pReading = ctx.power
    let isRegen = pReading.isRegen
    let realPowerFrac = dClamp(isRegen ? pReading.regenFrac : pReading.outputFrac, 0.0, 1.0)
    let signedWatts = pReading.watts ?? 0.0

    let displaySpeedFrac = isSweeping ? sweepFrac : realSpeedFrac
    let displayPowerFrac = isSweeping ? sweepFrac : realPowerFrac

    let footerH = dClamp(work.height * 0.125, mHy(m, 34.0), mHy(m, 48.0))
    let arenaTop = work.minY + mHy(m, 10.0)
    let arenaBot = work.maxY - footerH - mHy(m, 8.0)
    let arenaH = dMax(120.0, arenaBot - arenaTop)
    let hero = stage.upperHeroSlot.rect
    let navActive = stage.navMixEase > 0.12

    // 计算双盘位置与半径
    let dialCy = arenaTop + arenaH * 0.50
    let leftCx: Double
    let leftR: Double
    let rightCx: Double
    let rightR: Double
    let showRightDial: Bool

    if navActive {
        leftCx = hero.midX
        leftR = dMin(hero.width * 0.44, arenaH * 0.44)
        rightCx = hero.maxX - mWx(m, 56.0)
        rightR = dMin(mWx(m, 44.0), arenaH * 0.22)
        showRightDial = hero.width >= mWx(m, 340.0)
    } else {
        let usableW = hero.width
        leftR = dMin(usableW * 0.225, arenaH * 0.44)
        rightR = leftR * 0.90
        leftCx = hero.minX + usableW * 0.28
        rightCx = hero.minX + usableW * 0.72
        showRightDial = true
    }

    // 左表：经典复古速度大表
    let speedActiveColor = displaySpeedFrac >= 0.80
        ? classicTwinDialPalette.accentDanger
        : classicTwinDialPalette.accentPrimary
    drawClassicDialRing(
        canvas: canvas,
        cx: leftCx,
        cy: dialCy,
        radius: leftR,
        fraction: displaySpeedFrac,
        activeColor: speedActiveColor,
        needleColor: classicTwinDialPalette.accentPrimary,
        majorTicks: 10,
        trackWidth: mLine(m, 8.5),
        drawNeedle: true
    )

    canvas.drawText(
        text: isSweeping ? "SELF CHECK" : "TWIN DIAL",
        x: leftCx,
        y: dialCy - leftR * 0.46,
        size: mSp(m, 11.0),
        weight: DashFontWeight.semibold,
        color: classicTwinDialPalette.accentSecondary,
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: dashboardSpeedText(snapshot),
        x: leftCx,
        y: dialCy + leftR * 0.16,
        size: dMax(42.0, leftR * 0.68),
        weight: DashFontWeight.bold,
        color: classicTwinDialPalette.textPrimary,
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: "KM/H",
        x: leftCx,
        y: dialCy + leftR * 0.48,
        size: mSp(m, 12.0),
        weight: DashFontWeight.semibold,
        color: classicTwinDialPalette.textMuted,
        align: DashTextAlign.center
    )

    // 右表：功率 / 动能回收副表
    if showRightDial {
        let powerColor = isRegen
            ? classicTwinDialPalette.accentRegen
            : (displayPowerFrac >= 0.80 ? classicTwinDialPalette.accentDanger : classicTwinDialPalette.accentSecondary)
        drawClassicDialRing(
            canvas: canvas,
            cx: rightCx,
            cy: dialCy,
            radius: rightR,
            fraction: displayPowerFrac,
            activeColor: powerColor,
            needleColor: classicTwinDialPalette.accentPrimary,
            majorTicks: 8,
            trackWidth: mLine(m, navActive ? 6.0 : 7.5),
            drawNeedle: !navActive
        )
        canvas.drawText(
            text: isRegen ? "REGEN" : "POWER",
            x: rightCx,
            y: dialCy - rightR * 0.44,
            size: mSp(m, 10.5),
            weight: DashFontWeight.semibold,
            color: classicTwinDialPalette.textMuted,
            align: DashTextAlign.center
        )
        canvas.drawText(
            text: formatPowerCompact(signedWatts),
            x: rightCx,
            y: dialCy + rightR * 0.14,
            size: dMax(20.0, rightR * 0.34),
            weight: DashFontWeight.bold,
            color: powerColor,
            align: DashTextAlign.center
        )
        canvas.drawText(
            text: "WATT",
            x: rightCx,
            y: dialCy + rightR * 0.46,
            size: mSp(m, 11.0),
            weight: DashFontWeight.semibold,
            color: classicTwinDialPalette.textMuted,
            align: DashTextAlign.center
        )
    }

    // 底部紧凑暖金分割线与基础遥测栏
    let footY = arenaBot + mHy(m, 4.0)
    let footX0 = stage.lowerLeftSlot.rect.minX
    let footX1 = stage.lowerRightSlot.rect.maxX
    canvas.drawLine(
        x1: footX0,
        y1: footY,
        x2: footX1,
        y2: footY,
        color: classicTwinDialPalette.surfaceStroke,
        width: 1.0,
        cap: DashLineCap.butt
    )

    let textY = footY + footerH * 0.62
    let batText = "BAT " + fmt0(toDouble(snapshot.vehicleBatteryPercent ?? 0)) + "%"
    let tripText = "TRIP " + fmt1(snapshot.tripDistanceKm) + " km"
    let clockText = snapshotClockText(snapshot)
    canvas.drawText(
        text: batText,
        x: footX0 + mWx(m, 8.0),
        y: textY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.semibold,
        color: classicTwinDialPalette.accentSecondary,
        align: DashTextAlign.left
    )
    canvas.drawText(
        text: tripText,
        x: (footX0 + footX1) * 0.5,
        y: textY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.semibold,
        color: classicTwinDialPalette.textPrimary,
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: clockText,
        x: footX1 - mWx(m, 8.0),
        y: textY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.semibold,
        color: classicTwinDialPalette.textMuted,
        align: DashTextAlign.right
    )

    // 导航视口热插拔
    drawNavViewportWidget(
        canvas: canvas,
        slot: stage.navSlot,
        slideOffsetX: stage.navSlideOffsetX,
        ctx: ctx,
        pal: classicTwinDialPalette,
        frameStyle: NavFrameStyle.sportBezel
    )
}

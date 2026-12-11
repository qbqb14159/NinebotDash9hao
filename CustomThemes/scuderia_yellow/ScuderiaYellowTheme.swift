// Copyright (c) 2026 NinebotDash9hao Contributors
// SPDX-License-Identifier: GPL-3.0-only

// @ninebot-theme
// id: scuderia_yellow
// name: 跃马黄表
// shortTag: 跃马黄表
// subtitle: 经典 Giallo Modena 鲜黄表盘 · 昼夜极高对比
// author: NinebotDash9hao
// entry: drawScuderiaYellowTheme
// reactive: true
// navigation: true
// mapBackdrop: true

private let scuderiaPalette = DashThemePalette(
    isDark: true,
    bgPrimary: rgba(10.0, 11.0, 14.0),
    surfaceFill: rgba(20.0, 22.0, 28.0, 0.96),
    surfaceStroke: rgba(255.0, 208.0, 0.0, 0.42),
    trackFill: rgba(255.0, 255.0, 255.0, 0.14),
    textPrimary: rgba(248.0, 250.0, 252.0),
    textSecondary: rgba(255.0, 208.0, 0.0),
    textMuted: rgba(148.0, 158.0, 174.0),
    accentPrimary: rgba(255.0, 208.0, 0.0),
    accentSecondary: rgba(220.0, 10.0, 45.0),
    accentWarn: rgba(255.0, 145.0, 0.0),
    accentDanger: rgba(217.0, 4.0, 41.0),
    accentRegen: rgba(34.0, 211.0, 154.0)
)

private func drawScuderiaEnergyBar(
    canvas: DashCanvas,
    x0: Double,
    y0: Double,
    width: Double,
    height: Double,
    fraction: Double,
    isRegen: Bool
) {
    let segments = 24
    let gap = 3.5
    let skew = 6.0
    let segW = dMax(4.0, (width - toDouble(segments - 1) * gap - skew) / toDouble(segments))
    let clamped = dClamp(fraction, 0.0, 1.0)

    for i in 0..<segments {
        let t = toDouble(i) / toDouble(segments - 1)
        let sx = x0 + toDouble(i) * (segW + gap)
        let lit = clamped > 0.01 && t <= clamped + 0.01
        let col: DashColor
        if lit {
            if isRegen {
                col = scuderiaPalette.accentRegen
            } else if t >= 0.80 {
                col = scuderiaPalette.accentDanger
            } else if t >= 0.52 {
                col = scuderiaPalette.accentWarn
            } else {
                col = scuderiaPalette.accentPrimary
            }
        } else {
            col = t >= 0.80 ? rgba(217.0, 4.0, 41.0, 0.22) : scuderiaPalette.trackFill
        }

        let p = DashPath()
        p.moveTo(sx + skew, y0)
        p.lineTo(sx + segW + skew, y0)
        p.lineTo(sx + segW, y0 + height)
        p.lineTo(sx, y0 + height)
        p.close()
        canvas.fillPath(path: p, color: col)
    }
}

func drawScuderiaYellowTheme(
    canvas: DashCanvas,
    powerFX: PowerFXState,
    reactiveFX: ReactiveThemeState,
    snapshot: TelemetrySnapshot
) {
    let ctx = beginReactiveThemeFrame(
        themeKey: "scuderia_yellow",
        canvas: canvas,
        state: reactiveFX,
        powerFX: powerFX,
        s: snapshot
    )
    let stage = resolveResponsiveStage(ctx: ctx, policy: UpperLayoutPolicy.expandHeroWhenNoNav)
    let m = ctx.metrics
    let work = stage.workRect

    // 深炭黑座舱背景
    canvas.fillRect(
        rect: DashRect(x: 0.0, y: 0.0, width: ctx.screen.width, height: ctx.screen.height),
        color: scuderiaPalette.bgPrimary
    )

    let speedFrac = dClamp(snapshot.speedKmh / dMax(40.0, snapshot.maxScaleKmh), 0.0, 1.0)
    let pReading = ctx.power
    let isRegen = pReading.isRegen
    let powerFrac = dClamp(isRegen ? pReading.regenFrac : pReading.outputFrac, 0.0, 1.0)
    let signedWatts = pReading.watts ?? 0.0

    let footerH = dClamp(work.height * 0.115, mHy(m, 32.0), mHy(m, 44.0))
    let barH = mHy(m, 14.0)
    let barY = work.maxY - footerH - barH - mHy(m, 12.0)
    let arenaTop = work.minY + mHy(m, 8.0)
    let arenaBot = barY - mHy(m, 10.0)
    let arenaH = dMax(110.0, arenaBot - arenaTop)

    let hero = stage.upperHeroSlot.rect
    let dialCx = hero.midX
    let dialCy = arenaTop + arenaH * 0.50
    let dialR = dMin(hero.width * 0.44, arenaH * 0.47)

    // 标志性法拉利 Giallo Modena 鲜黄表盘底面 + 金属灰外圈
    canvas.fillCircle(cx: dialCx, cy: dialCy, radius: dialR, color: rgba(255.0, 208.0, 0.0))
    canvas.drawArc(cx: dialCx, cy: dialCy, radius: dialR + 2.5, startDeg: 0.0, endDeg: 360.0, color: rgba(71.0, 85.0, 105.0), lineWidth: 4.5, cap: DashLineCap.butt)
    canvas.drawArc(cx: dialCx, cy: dialCy, radius: dialR - 3.0, startDeg: 0.0, endDeg: 360.0, color: rgba(17.0, 24.0, 39.0, 0.25), lineWidth: 1.2, cap: DashLineCap.butt)

    // 黑色高对比刻度 + 红线区
    let startDeg = 135.0
    let sweepDeg = 270.0
    for i in 0...20 {
        let t = toDouble(i) / 20.0
        let rad = (startDeg + sweepDeg * t) * DASH_PI / 180.0
        let isMajor = (i % 2 == 0)
        let rOut = dialR - 5.0
        let rIn = dialR - (isMajor ? dialR * 0.16 : dialR * 0.095)
        let tickCol = t >= 0.80 ? rgba(217.0, 4.0, 41.0) : rgba(17.0, 24.0, 39.0)
        canvas.drawLine(
            x1: dialCx + dCos(rad) * rIn,
            y1: dialCy + dSin(rad) * rIn,
            x2: dialCx + dCos(rad) * rOut,
            y2: dialCy + dSin(rad) * rOut,
            color: tickCol,
            width: isMajor ? 2.8 : 1.6,
            cap: DashLineCap.round
        )
    }

    // 经典法拉利红悬空外缘指针
    let nRad = (startDeg + sweepDeg * speedFrac) * DASH_PI / 180.0
    let nIn = dialR * 0.65
    let nOut = dialR - 8.0
    canvas.drawLine(
        x1: dialCx + dCos(nRad) * nIn,
        y1: dialCy + dSin(nRad) * nIn,
        x2: dialCx + dCos(nRad) * nOut,
        y2: dialCy + dSin(nRad) * nOut,
        color: rgba(220.0, 10.0, 45.0),
        width: 4.4,
        cap: DashLineCap.round
    )

    // 黄底黑字极高对比中心读数
    canvas.drawText(
        text: "SCUDERIA",
        x: dialCx,
        y: dialCy - dialR * 0.48,
        size: mSp(m, 11.5),
        weight: DashFontWeight.bold,
        color: rgba(17.0, 24.0, 39.0),
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: dashboardSpeedText(snapshot),
        x: dialCx,
        y: dialCy + dialR * 0.16,
        size: dMax(44.0, dialR * 0.64),
        weight: DashFontWeight.heavy,
        color: rgba(11.0, 15.0, 25.0),
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: "KM/H",
        x: dialCx,
        y: dialCy + dialR * 0.48,
        size: mSp(m, 12.0),
        weight: DashFontWeight.bold,
        color: rgba(55.0, 65.0, 81.0),
        align: DashTextAlign.center
    )

    // 下方 24 段倾斜分段红黄能量条
    let barX0 = stage.lowerLeftSlot.rect.minX + mWx(m, 6.0)
    let barX1 = stage.lowerRightSlot.rect.maxX - mWx(m, 6.0)
    drawScuderiaEnergyBar(
        canvas: canvas,
        x0: barX0,
        y0: barY,
        width: dMax(120.0, barX1 - barX0),
        height: barH,
        fraction: powerFrac,
        isRegen: isRegen
    )

    // 底部紧凑遥测栏
    let footY = barY + barH + footerH * 0.66
    let pText = (isRegen ? "REGEN " : "PWR ") + formatPowerCompact(signedWatts) + " W"
    let batText = "BAT " + fmt0(toDouble(snapshot.vehicleBatteryPercent ?? 0)) + "%"
    let tripText = "TRIP " + fmt1(snapshot.tripDistanceKm) + " km"
    canvas.drawText(
        text: pText,
        x: barX0,
        y: footY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.bold,
        color: isRegen ? scuderiaPalette.accentRegen : scuderiaPalette.accentPrimary,
        align: DashTextAlign.left
    )
    canvas.drawText(
        text: batText,
        x: (barX0 + barX1) * 0.5,
        y: footY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.semibold,
        color: scuderiaPalette.textPrimary,
        align: DashTextAlign.center
    )
    canvas.drawText(
        text: tripText,
        x: barX1,
        y: footY,
        size: mSp(m, 13.0),
        weight: DashFontWeight.semibold,
        color: scuderiaPalette.textMuted,
        align: DashTextAlign.right
    )

    // 导航视口热插拔
    drawNavViewportWidget(
        canvas: canvas,
        slot: stage.navSlot,
        slideOffsetX: stage.navSlideOffsetX,
        ctx: ctx,
        pal: scuderiaPalette,
        frameStyle: NavFrameStyle.sportBezel
    )
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Interactive touch-drag overlay for repositioning the universal power waveform card
/// directly on the landscape full-screen dashboard. Positions are saved per theme as
/// normalized `[0...1, 0...1]` coordinates so phone full-screen, home preview, and
/// vehicle TFT casting all stay aligned and within safe bounds.
struct PowerWaveformDragOverlay: View {
    let screenProfile: DashScreenProfile
    let themeId: String
    let showControls: Bool
    let isTouchLocked: Bool
    let onDraggingChanged: (Bool) -> Void

    @ObservedObject private var customStore = CustomFeatureStore.shared
    @State private var isDragging = false
    @State private var dragStartCardOrigin: CGPoint?
    @State private var draggingPosition: PowerWaveformNormalizedPosition?
    @State private var resetToastText: String?
    @State private var resetToastTask: Task<Void, Never>?

    private var effectivePosition: PowerWaveformNormalizedPosition? {
        draggingPosition ?? customStore.powerWaveformPosition(forThemeId: themeId)
    }

    var body: some View {
        GeometryReader { geo in
            if customStore.powerWaveformOverlayEnabled && !isTouchLocked {
                let fitted = Self.aspectFitRect(
                    contentWidth: screenProfile.width,
                    contentHeight: screenProfile.height,
                    in: geo.size
                )
                let scale = fitted.width / max(1.0, screenProfile.width)
                let cardRect = PowerWaveformOverlayState.cardRect(
                    for: screenProfile,
                    themeId: themeId,
                    customPosition: effectivePosition
                )
                let cardViewFrame = CGRect(
                    x: fitted.minX + cardRect.minX * scale,
                    y: fitted.minY + cardRect.minY * scale,
                    width: cardRect.width * scale,
                    height: cardRect.height * scale
                )

                ZStack {
                    draggableCardHandle(
                        cardRect: cardRect,
                        cardViewFrame: cardViewFrame,
                        scale: scale
                    )

                    if let toast = resetToastText {
                        VStack {
                            Spacer()
                            Text(toast)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.76), in: Capsule())
                                .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.8))
                                .padding(.bottom, showControls ? 64 : 20)
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }
                .coordinateSpace(name: "powerWaveformCanvas")
                .onChange(of: themeId) { _ in
                    if isDragging {
                        isDragging = false
                        onDraggingChanged(false)
                    }
                    dragStartCardOrigin = nil
                    draggingPosition = nil
                }
                .onDisappear {
                    resetToastTask?.cancel()
                    if isDragging {
                        isDragging = false
                        onDraggingChanged(false)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func draggableCardHandle(
        cardRect: DashRect,
        cardViewFrame: CGRect,
        scale: CGFloat
    ) -> some View {
        let showGuide = isDragging || showControls
        let borderColor: Color = isDragging ? DS.accent : Color.white.opacity(0.75)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                .fill(isDragging ? DS.accent.opacity(0.10) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                        .stroke(
                            showGuide ? borderColor : Color.clear,
                            style: StrokeStyle(
                                lineWidth: isDragging ? 2.0 : 1.2,
                                dash: isDragging ? [] : [5, 4]
                            )
                        )
                )

            if showGuide {
                let badgeText: String = {
                    if let pos = draggingPosition {
                        return "松手保存 · \(Int((pos.x * 100).rounded()))%, \(Int((pos.y * 100).rounded()))%"
                    }
                    return customStore.powerWaveformPosition(forThemeId: themeId) != nil
                        ? "拖动调位 · 双击复位"
                        : "拖动调位"
                }()
                let badgeOffsetY: CGFloat = cardViewFrame.minY < 30 ? (cardViewFrame.height + 4) : -22
                Text(badgeText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        (isDragging ? DS.accent : Color.black.opacity(0.72)),
                        in: Capsule()
                    )
                    .offset(x: 4, y: badgeOffsetY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: max(44, cardViewFrame.width), height: max(44, cardViewFrame.height))
        .contentShape(Rectangle())
        .position(x: cardViewFrame.midX, y: cardViewFrame.midY)
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("powerWaveformCanvas"))
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        dragStartCardOrigin = CGPoint(x: cardRect.minX, y: cardRect.minY)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onDraggingChanged(true)
                    }
                    guard let start = dragStartCardOrigin, scale > 0.001 else { return }
                    let nextOriginX = Double(start.x) + Double(value.translation.width / scale)
                    let nextOriginY = Double(start.y) + Double(value.translation.height / scale)
                    let normalized = PowerWaveformOverlayState.normalizedPosition(
                        forCardOriginX: nextOriginX,
                        originY: nextOriginY,
                        on: screenProfile
                    )
                    draggingPosition = normalized
                    customStore.setPowerWaveformPosition(
                        normalized,
                        forThemeId: themeId,
                        persist: false
                    )
                }
                .onEnded { value in
                    if let start = dragStartCardOrigin, scale > 0.001 {
                        let finalOriginX = Double(start.x) + Double(value.translation.width / scale)
                        let finalOriginY = Double(start.y) + Double(value.translation.height / scale)
                        let finalPos = PowerWaveformOverlayState.normalizedPosition(
                            forCardOriginX: finalOriginX,
                            originY: finalOriginY,
                            on: screenProfile
                        )
                        customStore.setPowerWaveformPosition(
                            finalPos,
                            forThemeId: themeId,
                            persist: true
                        )
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    isDragging = false
                    dragStartCardOrigin = nil
                    draggingPosition = nil
                    onDraggingChanged(false)
                }
        )
        .onTapGesture(count: 2) {
            guard customStore.powerWaveformPosition(forThemeId: themeId) != nil else { return }
            customStore.setPowerWaveformPosition(nil, forThemeId: themeId, persist: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("已重置当前主题浮窗位置")
        }
    }

    private func showToast(_ text: String) {
        resetToastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            resetToastText = text
        }
        resetToastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) {
                    resetToastText = nil
                }
            }
        }
    }

    private static func aspectFitRect(
        contentWidth: Double,
        contentHeight: Double,
        in container: CGSize
    ) -> CGRect {
        let cw = max(1.0, contentWidth)
        let ch = max(1.0, contentHeight)
        let vw = max(1.0, Double(container.width))
        let vh = max(1.0, Double(container.height))
        let scale = min(vw / cw, vh / ch)
        let drawW = cw * scale
        let drawH = ch * scale
        let x = (vw - drawW) * 0.5
        let y = (vh - drawH) * 0.5
        return CGRect(x: x, y: y, width: drawW, height: drawH)
    }
}
#endif

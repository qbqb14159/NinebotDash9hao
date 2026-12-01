import NavHUDCore
import SwiftUI

/// 手机端沉浸式全屏横屏仪表预览界面（液态玻璃悬浮快捷操作栏）
struct FullScreenHUDView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var showControls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            HUDCanvasView(hub: coordinator.previewHub)
                .aspectRatio(
                    CGFloat(coordinator.settings.screenSize.pixelWidth) / CGFloat(coordinator.settings.screenSize.pixelHeight),
                    contentMode: .fit
                )
                .ignoresSafeArea()

            if showControls {
                VStack {
                    HStack(spacing: 10) {
                        Button {
                            dismiss()
                        } label: {
                            Label("退出全屏", systemImage: "xmark.circle.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            coordinator.cycleNextTheme()
                        } label: {
                            Label(coordinator.settings.themeStyle.title, systemImage: "paintpalette.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(tint: .cyan, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            coordinator.settings.safeAreaMode = (coordinator.settings.safeAreaMode == .ninebotAvoidance)
                                ? .phoneStandalone : .ninebotAvoidance
                        } label: {
                            Text(coordinator.settings.safeAreaMode == .phoneStandalone ? "手机独立模式" : "九号避让模式")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            coordinator.settings.navDisplayMode = (coordinator.settings.navDisplayMode == .darkStreetMap)
                                ? .simpleArrow : .darkStreetMap
                        } label: {
                            Text(coordinator.settings.navDisplayMode == .simpleArrow ? "简易模式" : "街景模式")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            coordinator.toggleCasting()
                        } label: {
                            Label(
                                coordinator.castTelemetry.isCasting ? "停止投屏" : "开始投屏",
                                systemImage: coordinator.castTelemetry.isCasting ? "stop.fill" : "dot.radiowaves.left.and.right"
                            )
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .liquidGlassCapsule(tint: coordinator.castTelemetry.isCasting ? .red : .cyan, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls.toggle()
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            coordinator.isFullScreenPresented = true
        }
        .onDisappear {
            coordinator.isFullScreenPresented = false
        }
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

/// Display mode for offline ride replay.
public enum TripPlaybackDisplayMode: String, CaseIterable, Sendable, Codable, Identifiable {
    case map = "map"
    case dashboard = "dashboard"
    case combined = "combined"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .map: return "地图"
        case .dashboard: return "仪表"
        case .combined: return "组合"
        }
    }
}

/// Output of rendering a single offline dashboard replay frame.
public struct RideDashboardReplayRenderOutput: @unchecked Sendable {
    public let image: CGImage
    public let frame: RidePlaybackFrame
    public let snapshot: TelemetrySnapshot
    public let selection: ThemeSelection
    public let waveformSamples: [Double]
    public let didResetStatefulEffects: Bool
    public let isLightAppearance: Bool
}

/// Strictly isolated offline real-dashboard replay session.
///
/// Isolation & correctness guarantees:
/// - Owns a dedicated `DashboardRenderer` (`isPreviewRenderer = true`, `overlaySessionHub = nil`)
///   and a dedicated `HotThemeStore` instance so FluxVM `FluxModuleInstance` state, sprite caches,
///   and pixel buffer pools are completely isolated from live casting, BLE, navigation, and `CustomRideSessionHub.shared`.
/// - Deterministically rebuilds the rolling 15-second power waveform from historical telemetry on every frame
///   without ever bridging across telemetry gaps (> 5s) or explicit segment boundaries.
/// - Resets stateful renderer effects (`powerFX`, `reactiveFX`, `nitroFX`, `customOverlayHub`) whenever
///   playback seeks, reverses, jumps across a gap, or switches theme.
/// - Never mutates `GlobalDashboardLightMode` or `GlobalPowerWaveformOverlay`.
public final class RideDashboardReplaySession: @unchecked Sendable {
    public static let maxContinuousForwardStepSec: TimeInterval = 1.5

    public let playbackEngine: RidePlaybackEngine
    public let hotThemeStore: HotThemeStore
    private let renderer: DashboardRenderer
    private let lock = NSLock()

    private var lastRenderedElapsedSec: TimeInterval?
    private var lastThemeSelection: ThemeSelection?
    private var lastWasTelemetryGap: Bool = false

    public init(
        trip: RecordedTrip,
        hotThemeStore: HotThemeStore = HotThemeStore(),
        spriteCacheByteLimit: Int = 16 * 1024 * 1024
    ) {
        self.playbackEngine = RidePlaybackEngine(trip: trip)
        self.hotThemeStore = hotThemeStore
        let r = DashboardRenderer(spriteCacheByteLimit: spriteCacheByteLimit)
        r.isPreviewRenderer = true
        r.overlaySessionHub = nil
        r.hotThemeStore = hotThemeStore
        r.skipPowerWaveformIngest = true
        self.renderer = r
    }

    public var isRendererIsolated: Bool {
        lock.withLock {
            renderer.isPreviewRenderer && renderer.overlaySessionHub == nil
        }
    }

    /// Lists all built-in and installed FluxVM themes (including preinstalled Classic Twin Dial & Scuderia Yellow).
    public func availableThemes() -> [AnyThemeDescriptor] {
        hotThemeStore.allDescriptors()
    }

    /// Resolves a valid `ThemeSelection` (falling back to the first built-in theme if a hot theme is unavailable).
    public func resolveSelection(_ desired: ThemeSelection) -> ThemeSelection {
        switch desired {
        case .builtin:
            return desired
        case .hot(let installId):
            if hotThemeStore.isInstalled(installId) {
                return desired
            }
            return .builtin(DashboardTheme.allCases[0])
        }
    }

    /// Explicitly resets stateful theme effects & waveform cache.
    public func resetStatefulEffects() {
        lock.withLock {
            renderer.resetReplayStatefulEffects()
            lastRenderedElapsedSec = nil
            lastThemeSelection = nil
            lastWasTelemetryGap = false
        }
    }

    /// Releases pixel buffer pools and sprite caches when exiting replay or entering background.
    public func releaseResources() {
        lock.withLock {
            renderer.resetReplayStatefulEffects()
            renderer.releaseRenderCaches()
            lastRenderedElapsedSec = nil
            lastThemeSelection = nil
            lastWasTelemetryGap = false
        }
    }

    /// Renders a single historical frame through the real `DashboardRenderer` engine (built-in or FluxVM).
    public func renderFrame(
        atElapsed elapsedSec: TimeInterval,
        selection: ThemeSelection,
        screenProfile: DashScreenProfile = .fiveInch,
        showPowerWaveform: Bool = true,
        lightAppearanceOverride: Bool? = nil
    ) -> RideDashboardReplayRenderOutput? {
        let frame = playbackEngine.frame(atElapsed: elapsedSec)
        let snapshot = playbackEngine.makeTelemetrySnapshot(for: frame)
        let waveform = playbackEngine.powerWaveformWindow(endingAtElapsed: frame.elapsedSec)
        let effectiveSelection = resolveSelection(selection)

        return lock.withLock {
            let needsReset: Bool
            if let prevElapsed = lastRenderedElapsedSec, let prevSelection = lastThemeSelection {
                let reversed = frame.elapsedSec < prevElapsed - 1e-6
                let jumpedForward = (frame.elapsedSec - prevElapsed) > Self.maxContinuousForwardStepSec
                let themeChanged = effectiveSelection != prevSelection
                let gapToggled = frame.isTelemetryGap != lastWasTelemetryGap
                needsReset = reversed || jumpedForward || themeChanged || gapToggled
            } else {
                needsReset = true
            }

            if needsReset {
                renderer.resetReplayStatefulEffects()
            }

            renderer.isPreviewRenderer = true
            renderer.overlaySessionHub = nil
            renderer.skipPowerWaveformIngest = true
            renderer.powerWaveformEnabledOverride = showPowerWaveform
            renderer.lightAppearanceOverride = lightAppearanceOverride
            renderer.replacePowerWaveformWindow(
                samples: waveform,
                latestTimestamp: frame.isTelemetryGap ? nil : frame.timestamp
            )

            guard let buffer = renderer.renderPixelBuffer(
                snapshot: snapshot,
                selection: effectiveSelection,
                screenProfile: screenProfile,
                drawKeepoutGuides: false
            ), let cgImage = renderer.makeCGImage(from: buffer) else {
                return nil
            }

            let desc = hotThemeStore.descriptor(for: effectiveSelection)
            let effectiveLight = lightAppearanceOverride ?? (desc.isLightAppearance || GlobalDashboardLightMode.isEnabled)

            lastRenderedElapsedSec = frame.elapsedSec
            lastThemeSelection = effectiveSelection
            lastWasTelemetryGap = frame.isTelemetryGap

            return RideDashboardReplayRenderOutput(
                image: cgImage,
                frame: frame,
                snapshot: snapshot,
                selection: effectiveSelection,
                waveformSamples: renderer.currentPowerWaveformSamples,
                didResetStatefulEffects: needsReset,
                isLightAppearance: effectiveLight
            )
        }
    }
}

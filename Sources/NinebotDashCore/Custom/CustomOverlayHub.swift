// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Single-gateway post-frame overlay hub invoked from the existing 1-line hook in `DashboardRenderer`.
///
/// Architectural invariants:
/// - **Strictly read-only**: NEVER calls `ingestTelemetry` or mutates `CustomRideSessionHub`.
/// - **Preview / Demo isolated**: When `isPreview == true`, `snapshot.isSimulated == true`,
///   `snapshot.telemetrySource == .demo`, or `sessionHub == nil`, real ride session metrics and BMS state
///   are never accessed or displayed.
/// - Automatically covers all built-in themes, FluxVM hot-loaded themes, and daytime light mode.
public final class CustomOverlayHub: @unchecked Sendable {
    public let powerWaveform: PowerWaveformOverlayState
    public let safetyGuardian: SafetyGuardianState
    public let navigationEnergy: NavigationEnergyOverlayState

    public init(
        powerWaveform: PowerWaveformOverlayState = PowerWaveformOverlayState(),
        safetyGuardian: SafetyGuardianState = SafetyGuardianState(),
        navigationEnergy: NavigationEnergyOverlayState = NavigationEnergyOverlayState()
    ) {
        self.powerWaveform = powerWaveform
        self.safetyGuardian = safetyGuardian
        self.navigationEnergy = navigationEnergy
    }

    public func reset() {
        powerWaveform.reset()
        safetyGuardian.reset()
        navigationEnergy.reset()
    }

    /// Executes all custom post-frame overlays in a single unified pass using read-only snapshots.
    public func drawPostFrame(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        isLightTheme: Bool,
        themeId: String? = nil,
        sessionHub: CustomRideSessionHub? = .shared,
        isPreview: Bool = false,
        monotonicUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        powerWaveformEnabledOverride: Bool? = nil,
        skipPowerWaveformIngest: Bool = false
    ) {
        let isolated = isPreview || snapshot.isSimulated || snapshot.telemetrySource == .demo || sessionHub == nil
        let overlaySnapshot: CustomRideOverlaySnapshot = isolated
            ? CustomRideOverlaySnapshot()
            : (sessionHub?.currentOverlaySnapshot(atMonotonicUptime: monotonicUptime) ?? CustomRideOverlaySnapshot())

        powerWaveform.recordAndDrawIfEnabled(
            canvas: canvas,
            snapshot: snapshot,
            energyMetrics: overlaySnapshot.energyMetrics,
            isLightTheme: isLightTheme,
            themeId: themeId,
            enabledOverride: powerWaveformEnabledOverride,
            skipIngest: skipPowerWaveformIngest
        )

        safetyGuardian.evaluateAndDrawIfNeeded(
            canvas: canvas,
            snapshot: snapshot,
            bms: overlaySnapshot.bmsIsFresh ? overlaySnapshot.bmsTelemetry : nil,
            bmsConnected: overlaySnapshot.bmsIsFresh && overlaySnapshot.bmsConnected,
            isLightTheme: isLightTheme
        )

        if !isolated, let hub = sessionHub {
            let batteryInput = hub.currentBatteryEnergyInput(
                snapshot: snapshot,
                atMonotonicUptime: monotonicUptime,
                isDemoOrPreview: false
            )
            navigationEnergy.evaluateAndDrawIfNeeded(
                canvas: canvas,
                snapshot: snapshot,
                batteryInput: batteryInput,
                energyMetrics: overlaySnapshot.energyMetrics,
                isLightTheme: isLightTheme,
                monotonicUptime: monotonicUptime,
                allowTargetSocOverlay: !skipPowerWaveformIngest
            )
        }
    }
}

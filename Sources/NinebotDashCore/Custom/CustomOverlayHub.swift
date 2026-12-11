// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Single-gateway post-frame overlay hub invoked from the existing 1-line hook in `DashboardRenderer`.
///
/// Zero-conflict guarantee:
/// - Replaces the existing `powerWaveformFX.recordAndDrawIfEnabled(...)` call in `DashboardRenderer`
///   with `customOverlayHub.drawPostFrame(...)` (0 new hook lines in upstream files).
/// - Automatically covers all built-in themes, FluxVM hot-loaded themes, and daytime light mode.
public final class CustomOverlayHub: @unchecked Sendable {
    public let powerWaveform: PowerWaveformOverlayState
    public let safetyGuardian: SafetyGuardianState

    public init(
        powerWaveform: PowerWaveformOverlayState = PowerWaveformOverlayState(),
        safetyGuardian: SafetyGuardianState = SafetyGuardianState()
    ) {
        self.powerWaveform = powerWaveform
        self.safetyGuardian = safetyGuardian
    }

    public func reset() {
        powerWaveform.reset()
        safetyGuardian.reset()
    }

    /// Executes all custom post-frame overlays in a single unified pass.
    public func drawPostFrame(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        isLightTheme: Bool,
        sessionHub: CustomRideSessionHub = .shared
    ) {
        let energyMetrics = sessionHub.ingestRenderSnapshot(snapshot)
        let bmsState = sessionHub.currentBMSState()

        powerWaveform.recordAndDrawIfEnabled(
            canvas: canvas,
            snapshot: snapshot,
            energyMetrics: energyMetrics,
            isLightTheme: isLightTheme
        )

        safetyGuardian.evaluateAndDrawIfNeeded(
            canvas: canvas,
            snapshot: snapshot,
            bms: bmsState.telemetry,
            bmsConnected: bmsState.connected,
            isLightTheme: isLightTheme
        )
    }
}

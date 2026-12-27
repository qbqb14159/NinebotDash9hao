// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Thread-safe global toggle & read-only context cache for the navigation arrival battery overlay.
/// Renders on top of every theme via `CustomOverlayHub` with zero upstream theme edits.
public enum GlobalNavigationEnergyOverlay {
    private static let lock = NSLock()
    private static var _isEnabled: Bool = true
    private static var _cachedBaseline: HistoricalEnergyBaseline = HistoricalEnergyBaseline()
    private static var _activeRouteTotalDistanceMeters: Double? = nil
    private static var _initialRouteTotalDistanceMeters: Double? = nil
    private static var _hasRerouted: Bool = false
    private static var _navSessionID: UInt64 = 0
    private static var _lockedDestinationName: String = ""
    private static var _contextRevision: UInt64 = 0
    private static var _onDiagnosticLog: (@Sendable (String) -> Void)? = nil

    public static var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set { lock.withLock { _isEnabled = newValue } }
    }

    /// Optional rate-limited diagnostic callback for unavailable arrival-SOC predictions.
    public static var onDiagnosticLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onDiagnosticLog } }
        set { lock.withLock { _onDiagnosticLog = newValue } }
    }

    public static var cachedBaseline: HistoricalEnergyBaseline {
        get { lock.withLock { _cachedBaseline } }
        set {
            lock.withLock {
                _cachedBaseline = newValue
                _contextRevision &+= 1
            }
        }
    }

    public static var activeRouteTotalDistanceMeters: Double? {
        get { lock.withLock { _activeRouteTotalDistanceMeters } }
        set { lock.withLock { _activeRouteTotalDistanceMeters = newValue } }
    }

    public static var initialRouteTotalDistanceMeters: Double? {
        get { lock.withLock { _initialRouteTotalDistanceMeters } }
        set { lock.withLock { _initialRouteTotalDistanceMeters = newValue } }
    }

    public static var hasRerouted: Bool {
        get { lock.withLock { _hasRerouted } }
        set { lock.withLock { _hasRerouted = newValue } }
    }

    public static var navSessionID: UInt64 {
        lock.withLock { _navSessionID }
    }

    public static var contextRevision: UInt64 {
        lock.withLock { _contextRevision }
    }

    /// Bumps the invalidation revision whenever battery identity, connection state, profile, or baseline changes (NAV-06).
    public static func bumpContextRevision() {
        lock.withLock { _contextRevision &+= 1 }
    }

    /// Deterministic navigation session start hook (NAV-07): locks original route total distance before any HUD frame or reroute.
    public static func beginNavigationSession(
        sessionID: UInt64,
        destinationName: String,
        initialTotalDistanceMeters: Double
    ) {
        lock.withLock {
            _navSessionID = sessionID
            _lockedDestinationName = destinationName
            let validMeters = (initialTotalDistanceMeters.isFinite && initialTotalDistanceMeters > 0) ? initialTotalDistanceMeters : nil
            _initialRouteTotalDistanceMeters = validMeters
            _activeRouteTotalDistanceMeters = validMeters
            _hasRerouted = false
            _contextRevision &+= 1
        }
    }

    /// Deterministic reroute hook (NAV-07): preserves `_initialRouteTotalDistanceMeters` untouched while recording reroute state.
    public static func markRerouted(sessionID: UInt64, newRouteTotalDistanceMeters: Double) {
        lock.withLock {
            guard sessionID == _navSessionID || _navSessionID == 0 else { return }
            _hasRerouted = true
            if newRouteTotalDistanceMeters.isFinite && newRouteTotalDistanceMeters > 0 {
                _activeRouteTotalDistanceMeters = newRouteTotalDistanceMeters
            }
            _contextRevision &+= 1
        }
    }

    public static func endNavigationSession() {
        resetNavigationSessionBaseline()
    }

    public static func resetNavigationSessionBaseline() {
        lock.withLock {
            _navSessionID = 0
            _lockedDestinationName = ""
            _activeRouteTotalDistanceMeters = nil
            _initialRouteTotalDistanceMeters = nil
            _hasRerouted = false
            _contextRevision &+= 1
        }
    }
}

/// Production state machine decoupling in-flight async `routeRequestID` and `planningDestination`
/// from the committed active navigation `activeSessionID` and `activeDestination` (NAV-12 / NAV-15).
/// - Starting a new route planning request bumps ONLY `routeRequestID` and updates `planningDestination`,
///   leaving `activeSessionID` and `activeDestination` strictly untouched until the new route commits.
/// - Repeated destination switches (`A -> B -> C` where B is cancelled and C fails) ALWAYS preserve
///   the last committed `activeDestination` (A) and NEVER restore an uncommitted intermediate destination (B).
/// - Automatic reroutes bind strictly to the committed `activeSessionID` and bump ONLY `routeRequestID`.
public struct NavigationRouteSessionCoordinator: Sendable, Equatable {
    public struct RequestFailureOutcome: Sendable, Equatable {
        public let isCurrentRequest: Bool
        public let hasActiveSession: Bool
        public let activeDestination: NavigationPOI?
    }

    public private(set) var activeSessionID: UInt64 = 0
    public private(set) var routeRequestID: UInt64 = 0
    public private(set) var activeDestination: NavigationPOI? = nil
    public private(set) var planningDestination: NavigationPOI? = nil
    private var nextSessionSequence: UInt64 = 0

    public init() {}

    /// Begins an async route-planning request without disturbing the currently active session or destination.
    public mutating func beginRouteRequest(destination: NavigationPOI? = nil) -> (requestID: UInt64, baseSessionID: UInt64) {
        routeRequestID &+= 1
        planningDestination = destination
        return (routeRequestID, activeSessionID)
    }

    /// Commits a newly planned route once its async request succeeds; returns the newly allocated
    /// `activeSessionID`, or `nil` if the request was superseded/cancelled.
    /// Commits `planningDestination` to `activeDestination` ONLY upon success (NAV-15).
    public mutating func commitNewSession(requestID: UInt64, destination: NavigationPOI? = nil) -> UInt64? {
        guard requestID == routeRequestID else { return nil }
        nextSessionSequence &+= 1
        activeSessionID = nextSessionSequence
        if let explicitDest = destination {
            activeDestination = explicitDest
        } else if let planned = planningDestination {
            activeDestination = planned
        }
        planningDestination = nil
        return activeSessionID
    }

    /// Immediately commits a pre-fetched candidate route selection, superseding any in-flight request.
    public mutating func commitImmediateSession(destination: NavigationPOI? = nil) -> UInt64 {
        routeRequestID &+= 1
        nextSessionSequence &+= 1
        activeSessionID = nextSessionSequence
        if let destination {
            activeDestination = destination
        }
        planningDestination = nil
        return activeSessionID
    }

    /// Handles failure or cancellation of an in-flight route request without ever mutating `activeSessionID`
    /// or `activeDestination` (NAV-15).
    public mutating func failOrCancelRouteRequest(requestID: UInt64) -> RequestFailureOutcome {
        guard requestID == routeRequestID else {
            return RequestFailureOutcome(
                isCurrentRequest: false,
                hasActiveSession: activeSessionID != 0,
                activeDestination: activeDestination
            )
        }
        planningDestination = nil
        return RequestFailureOutcome(
            isCurrentRequest: true,
            hasActiveSession: activeSessionID != 0,
            activeDestination: activeDestination
        )
    }

    /// Begins an automatic reroute bound strictly to the active committed session.
    public mutating func beginRerouteRequest() -> (requestID: UInt64, sessionID: UInt64)? {
        guard activeSessionID != 0 else { return nil }
        routeRequestID &+= 1
        return (routeRequestID, activeSessionID)
    }

    /// Validates whether an in-flight route-planning failure/cancellation still belongs to the latest request.
    public func isCurrentRequest(_ requestID: UInt64) -> Bool {
        requestID == routeRequestID
    }

    /// Validates whether a completed reroute matches both the latest request and the active committed session.
    public func canApplyReroute(requestID: UInt64, sessionID: UInt64) -> Bool {
        sessionID != 0 && activeSessionID == sessionID && routeRequestID == requestID
    }

    /// Ends the active navigation session and invalidates all in-flight route/reroute requests.
    public mutating func endSession() {
        routeRequestID &+= 1
        activeSessionID = 0
        activeDestination = nil
        planningDestination = nil
    }

    /// Production HUD restoration helper shared by `DashboardController` and unit tests (NAV-18).
    /// When an in-flight route switch fails or is cancelled while an active navigation session exists,
    /// restores the real engine progress HUD (remaining distance, duration, progress, turn guidance)
    /// rather than resetting to `route.totalDistanceMeters`.
    public static func resolveHUDStateAfterPlanningEnded(
        outcome: RequestFailureOutcome,
        engineRestoredHUD: NavigationHUDState?,
        fallbackMode: NavigationTravelMode,
        isCancellation: Bool
    ) -> NavigationHUDState? {
        guard outcome.isCurrentRequest else { return nil }
        if outcome.hasActiveSession, let restored = engineRestoredHUD {
            return restored
        }
        return isCancellation
            ? NavigationHUDState(travelMode: fallbackMode)
            : NavigationHUDState(status: .error, travelMode: fallbackMode)
    }
}

/// Maintains a smoothed arrival-battery prediction and draws a compact top-right capsule
/// on `DashCanvas` strictly while active real navigation is running (0 footprint otherwise).
public final class NavigationEnergyOverlayState: @unchecked Sendable {
    private let lock = NSLock()
    private var smoother = NavigationEnergyPredictionSmoother()
    private var targetSocSmoother = NavigationTargetSocSmoother()
    private var lastDiagLogUptime: TimeInterval = -.infinity
    private var lastDiagReason: NavigationEnergyUnavailableReason? = nil

    public init() {}

    public func reset() {
        lock.withLock {
            smoother.reset()
            targetSocSmoother.reset()
            lastDiagLogUptime = -.infinity
            lastDiagReason = nil
        }
    }

    /// Computes compact pill rect anchored top-right, clear of status bar, floating keepout, and lower-right waveform card.
    public static func pillRect(for screen: DashScreenProfile, textLength: Int) -> DashRect {
        let w = max(320.0, screen.width)
        let h = max(240.0, screen.height)
        let estimatedW = min(224.0, max(144.0, Double(textLength) * 8.2 + 28.0))
        let pillH = 26.0
        let marginRight = 14.0
        let x = max(12.0, w - estimatedW - marginRight)
        var y = max(8.0, screen.topInset + 8.0)
        if let keepout = screen.floatingKeepout,
           screen.floatingAnchor == .topRight,
           y < keepout.maxY + 6.0 {
            y = keepout.maxY + 6.0
        }
        let maxY = max(y, h - pillH - max(12.0, screen.bottomInset + 8.0))
        return DashRect(x: x, y: min(y, maxY), width: estimatedW, height: pillH)
    }

    /// Production evaluation entry point (NAV-09 / NAV-10):
    /// - Purely read-only on `GlobalNavigationEnergyOverlay` (NEVER mutates `hasRerouted` during `.rerouting` frames).
    /// - Cache identity uses `NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)` so cache source
    ///   100% matches the predictor's actual resolved source and invalidates immediately on source fallback/expiry.
    public func evaluatePrediction(
        snapshot: TelemetrySnapshot,
        batteryInput: LiveBatteryEnergyInput,
        energyMetrics: CustomEnergyMetrics,
        monotonicUptime: TimeInterval
    ) -> NavigationEnergyPrediction? {
        guard GlobalNavigationEnergyOverlay.isEnabled else { return nil }
        guard let nav = snapshot.navigation,
              !nav.isDemoRoute,
              nav.status == .navigating || nav.status == .rerouting || nav.status == .arrived else {
            return nil
        }

        // NAV-10: Strictly read-only — NEVER set `GlobalNavigationEnergyOverlay.hasRerouted = true` during `.rerouting` render.
        let initialDistM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
        let hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
        let totalDistM: Double? = {
            if let cached = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters, cached.isFinite, cached > 0 {
                return cached
            }
            if !hasRerouted && nav.routeProgress > 0.05 && nav.routeProgress < 0.995 && nav.remainingDistanceMeters > 0 {
                return nav.remainingDistanceMeters / (1.0 - nav.routeProgress)
            }
            return nil
        }()

        let target = NavigationRouteEnergyTarget(
            isNavigating: true,
            isArrived: nav.status == .arrived,
            isRerouting: nav.status == .rerouting,
            isDemoRoute: nav.isDemoRoute,
            remainingDistanceMeters: nav.remainingDistanceMeters,
            remainingDurationSeconds: nav.remainingDurationSeconds > 0 ? nav.remainingDurationSeconds : nil,
            routeTotalDistanceMeters: totalDistM,
            initialRouteTotalDistanceMeters: initialDistM,
            hasRerouted: hasRerouted,
            trafficLightsCount: nil,
            travelMode: nav.travelMode,
            usedLongDistanceFallback: false
        )

        let baseline = GlobalNavigationEnergyOverlay.cachedBaseline
        // NAV-09: Derive source cache key strictly from the shared predictor battery resolver.
        let resolvedSourceKey = NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)
        let routeKey = "\(GlobalNavigationEnergyOverlay.navSessionID)|\(nav.destinationName)|\(Int((initialDistM ?? totalDistM ?? 0).rounded()))|\(hasRerouted ? 1 : 0)|\(resolvedSourceKey)|\(GlobalNavigationEnergyOverlay.contextRevision)"
        let (prediction, diagMessage): (NavigationEnergyPrediction, String?) = lock.withLock {
            let pred = smoother.update(
                routeKey: routeKey,
                uptimeSec: monotonicUptime,
                battery: batteryInput,
                liveEnergy: LiveEnergyConsumptionInput(metrics: energyMetrics),
                baseline: baseline,
                target: target
            )
            if !pred.isAvailable {
                let reasonChanged = pred.unavailableReason != lastDiagReason
                let elapsed = monotonicUptime - lastDiagLogUptime
                if reasonChanged || !lastDiagLogUptime.isFinite || elapsed >= 15.0 {
                    lastDiagReason = pred.unavailableReason
                    lastDiagLogUptime = monotonicUptime
                    let reasonStr = pred.unavailableReason?.rawValue ?? "unknown"
                    let socStr = batteryInput.bmsSocPercent.map { "\($0)%" } ?? "nil"
                    let remAhStr = batteryInput.bmsRemainingAh.map { String(format: "%.2f", $0) } ?? "nil"
                    let designAhStr = batteryInput.bmsDesignAh.map { String(format: "%.2f", $0) } ?? "nil"
                    let nomVStr = batteryInput.bmsNominalVoltageV.map { String(format: "%.1f", $0) } ?? "nil"
                    let msg = String(
                        format: "到达电量不可用：unavailableReason=%@ | bmsConnected=%@ bmsIsFresh=%@ bmsSoc=%@ bmsRemAh=%@ bmsDesignAh=%@ bmsNominalV=%@ | baselineScope=%@ rollingWindowKm=%.2f",
                        reasonStr,
                        batteryInput.bmsConnected ? "true" : "false",
                        batteryInput.bmsIsFresh ? "true" : "false",
                        socStr,
                        remAhStr,
                        designAhStr,
                        nomVStr,
                        baseline.scope.rawValue,
                        energyMetrics.windowDistanceKm
                    )
                    return (pred, msg)
                }
            } else {
                lastDiagReason = nil
            }
            return (pred, nil)
        }
        if let diagMessage {
            GlobalNavigationEnergyOverlay.onDiagnosticLog?(diagMessage)
        }
        if !snapshot.isSimulated && snapshot.telemetrySource != .demo && !batteryInput.isDemoOrPreview {
            let activeNavId = GlobalNavigationEnergyOverlay.navSessionID
            if activeNavId > 0 {
                NavigationArrivalReviewCoordinator.shared.observePredictionAndTelemetry(
                    navSessionId: String(activeNavId),
                    prediction: prediction,
                    batteryInput: batteryInput,
                    currentRideDistanceKm: snapshot.tripDistanceKm,
                    currentSpeedKmh: snapshot.speedKmh,
                    bmsConnected: batteryInput.bmsConnected,
                    isDemoMode: false
                )
            }
        }
        return prediction
    }

    public func evaluateAndDrawIfNeeded(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        batteryInput: LiveBatteryEnergyInput,
        energyMetrics: CustomEnergyMetrics,
        isLightTheme: Bool,
        monotonicUptime: TimeInterval,
        allowTargetSocOverlay: Bool = true
    ) {
        let primaryPrediction = evaluatePrediction(
            snapshot: snapshot,
            batteryInput: batteryInput,
            energyMetrics: energyMetrics,
            monotonicUptime: monotonicUptime
        )
        var primaryRect: DashRect? = nil
        if let prediction = primaryPrediction {
            let (label, _) = Self.compactPillText(for: prediction)
            primaryRect = Self.pillRect(for: canvas.screen, textLength: label.count)
            Self.draw(canvas: canvas, prediction: prediction, isLightTheme: isLightTheme)
        }

        guard allowTargetSocOverlay, GlobalNavigationTargetSocOverlay.isEnabled else { return }
        guard let nav = snapshot.navigation,
              !nav.isDemoRoute,
              nav.status == .navigating || nav.status == .rerouting || nav.status == .arrived else {
            return
        }

        let forwardPred: NavigationEnergyPrediction
        if let existing = primaryPrediction {
            forwardPred = existing
        } else {
            let initialDistM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
            let hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
            let totalDistM = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters
            let target = NavigationRouteEnergyTarget(
                isNavigating: true,
                isArrived: nav.status == .arrived,
                isRerouting: nav.status == .rerouting,
                isDemoRoute: nav.isDemoRoute,
                remainingDistanceMeters: nav.remainingDistanceMeters,
                remainingDurationSeconds: nav.remainingDurationSeconds > 0 ? nav.remainingDurationSeconds : nil,
                routeTotalDistanceMeters: totalDistM,
                initialRouteTotalDistanceMeters: initialDistM,
                hasRerouted: hasRerouted,
                trafficLightsCount: nil,
                travelMode: nav.travelMode,
                usedLongDistanceFallback: false
            )
            forwardPred = NavigationEnergyPredictor.predict(
                battery: batteryInput,
                liveEnergy: LiveEnergyConsumptionInput(metrics: energyMetrics),
                baseline: GlobalNavigationEnergyOverlay.cachedBaseline,
                target: target
            )
        }

        let resolvedSourceKey = NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)
        let routeKey = "\(GlobalNavigationEnergyOverlay.navSessionID)|\(nav.destinationName)|\(resolvedSourceKey)"
        let targetSoc = GlobalNavigationTargetSocOverlay.targetArrivalSocPercent
        let ecoReport = GlobalNavigationTargetSocOverlay.cachedEcoSpeedReport
        let combinedRev = GlobalNavigationTargetSocOverlay.combinedContextRevision
        let evaluation = lock.withLock {
            targetSocSmoother.update(
                contextRevision: combinedRev,
                routeKey: routeKey,
                uptimeSec: monotonicUptime,
                isRerouting: nav.status == .rerouting,
                battery: batteryInput,
                liveEnergy: LiveEnergyConsumptionInput(metrics: energyMetrics),
                baseline: GlobalNavigationEnergyOverlay.cachedBaseline,
                prediction: forwardPred,
                targetArrivalSocPercent: targetSoc,
                remainingDistanceMeters: nav.remainingDistanceMeters,
                roadSpeedLimitKmh: nil,
                ecoSpeedReport: ecoReport
            )
        }
        GlobalNavigationTargetSocOverlay.latestEvaluation = evaluation
        Self.drawTargetSocPill(
            canvas: canvas,
            evaluation: evaluation,
            isLightTheme: isLightTheme,
            below: primaryRect
        )
    }

    public static func compactPillText(for prediction: NavigationEnergyPrediction) -> (text: String, tone: PillTone) {
        if !prediction.isAvailable {
            switch prediction.unavailableReason {
            case .missingBatteryCapacity:
                return ("到达 --% · 缺容量", .muted)
            case .insufficientEnergyData:
                return ("到达 --% · 样本不足", .muted)
            case .noBatteryTelemetry:
                return ("到达 --% · 无电量", .muted)
            default:
                return ("到达 --%", .muted)
            }
        }

        if prediction.isArrived, let soc = prediction.arrivalSocPercent {
            return ("已到达 · 余 \(Int(soc.rounded()))%", .safe)
        }

        let approxPrefix = (prediction.confidence == .low) ? "~" : ""
        guard let arrSoc = prediction.arrivalSocPercent else {
            return ("到达 --%", .muted)
        }

        if !prediction.canReachDestination {
            let deficitPct = Int(abs(arrSoc).rounded())
            return ("电量不足 · 缺约 \(deficitPct)%", .danger)
        }

        let arrInt = Int(arrSoc.rounded())
        let tone: PillTone = arrSoc < 10.0 ? .danger : (arrSoc <= 20.0 ? .warning : .safe)

        if let rtSoc = prediction.roundTripArrivalSocPercent {
            let isReroutedEst = prediction.roundTripMode == .reroutedOriginalBaselineEstimate
            let rtPrefix = (prediction.confidence == .low || isReroutedEst) ? "~" : ""
            if prediction.canCompleteRoundTrip {
                return ("到 \(approxPrefix)\(arrInt)% · 往返 \(rtPrefix)\(Int(rtSoc.rounded()))%", tone)
            } else {
                // NAV-07: Explicitly mark rerouted estimation even when return leg is insufficient
                let suffix = isReroutedEst ? "返程不足(估)" : "返程不足"
                return ("到 \(approxPrefix)\(arrInt)% · \(suffix)", tone == .safe ? .warning : tone)
            }
        }
        return ("到 \(approxPrefix)\(arrInt)%", tone)
    }

    public enum PillTone: Equatable, Sendable {
        case safe
        case warning
        case danger
        case muted
    }

    public static func draw(
        canvas: DashCanvas,
        prediction: NavigationEnergyPrediction,
        isLightTheme: Bool
    ) {
        let (label, tone) = compactPillText(for: prediction)
        let rect = pillRect(for: canvas.screen, textLength: label.count)

        let surfaceFill = isLightTheme
            ? DashColor(r: 255, g: 255, b: 255, a: 0.92)
            : DashColor(r: 12, g: 16, b: 24, a: 0.86)
        let surfaceStroke = isLightTheme
            ? DashColor(r: 185, g: 196, b: 212, a: 0.95)
            : DashColor(r: 86, g: 106, b: 136, a: 0.70)

        let accentColor: DashColor = {
            switch tone {
            case .safe:
                return isLightTheme
                    ? DashColor(r: 16, g: 148, b: 86, a: 1.0)
                    : DashColor(r: 52, g: 211, b: 153, a: 1.0)
            case .warning:
                return isLightTheme
                    ? DashColor(r: 217, g: 119, b: 6, a: 1.0)
                    : DashColor(r: 251, g: 191, b: 36, a: 1.0)
            case .danger:
                return isLightTheme
                    ? DashColor(r: 220, g: 38, b: 38, a: 1.0)
                    : DashColor(r: 248, g: 113, b: 113, a: 1.0)
            case .muted:
                return isLightTheme
                    ? DashColor(r: 92, g: 104, b: 120, a: 1.0)
                    : DashColor(r: 168, g: 182, b: 204, a: 0.92)
            }
        }()

        let textColor = isLightTheme
            ? DashColor(r: 22, g: 28, b: 38, a: 1.0)
            : DashColor(r: 238, g: 244, b: 252, a: 1.0)

        canvas.save()
        canvas.drawSolidCard(rect: rect, fill: surfaceFill, stroke: surfaceStroke, radius: 13.0)

        // Leading status dot
        let dotR = 3.5
        let dotX = rect.minX + 11.0
        let dotY = rect.midY
        canvas.fillCircle(cx: dotX, cy: dotY, radius: dotR, color: accentColor)

        canvas.drawText(
            text: label,
            x: rect.minX + 20.0,
            y: rect.midY,
            size: 11.0,
            weight: .semibold,
            color: tone == .danger ? accentColor : textColor,
            align: .left,
            monoDigits: true
        )
        canvas.restore()
    }

    /// Computes compact target-SOC pill rect stacked safely below the primary arrival-SOC pill (or top-right if primary is off).
    public static func targetSocPillRect(
        for screen: DashScreenProfile,
        textLength: Int,
        below primaryRect: DashRect?
    ) -> DashRect {
        let w = max(320.0, screen.width)
        let h = max(240.0, screen.height)
        let estimatedW = min(216.0, max(136.0, Double(textLength) * 7.8 + 26.0))
        let pillH = 22.0
        let marginRight = 14.0
        let x = max(12.0, w - estimatedW - marginRight)
        var y: Double
        if let primaryRect {
            y = primaryRect.maxY + 5.0
        } else {
            y = max(8.0, screen.topInset + 8.0)
            if let keepout = screen.floatingKeepout,
               screen.floatingAnchor == .topRight,
               y < keepout.maxY + 6.0 {
                y = keepout.maxY + 6.0
            }
        }
        let maxY = max(y, h - pillH - max(12.0, screen.bottomInset + 8.0))
        return DashRect(x: x, y: min(y, maxY), width: estimatedW, height: pillH)
    }

    public static func drawTargetSocPill(
        canvas: DashCanvas,
        evaluation: NavigationTargetSocEvaluation,
        isLightTheme: Bool,
        below primaryRect: DashRect?
    ) {
        guard let (label, tone) = GlobalNavigationTargetSocOverlay.compactPillText(for: evaluation) else { return }
        let rect = targetSocPillRect(for: canvas.screen, textLength: label.count, below: primaryRect)

        let surfaceFill = isLightTheme
            ? DashColor(r: 255, g: 255, b: 255, a: 0.90)
            : DashColor(r: 12, g: 16, b: 24, a: 0.84)
        let surfaceStroke = isLightTheme
            ? DashColor(r: 185, g: 196, b: 212, a: 0.90)
            : DashColor(r: 86, g: 106, b: 136, a: 0.65)
        let accentColor: DashColor = {
            switch tone {
            case .safe:
                return isLightTheme
                    ? DashColor(r: 16, g: 148, b: 86, a: 1.0)
                    : DashColor(r: 52, g: 211, b: 153, a: 1.0)
            case .warning:
                return isLightTheme
                    ? DashColor(r: 217, g: 119, b: 6, a: 1.0)
                    : DashColor(r: 251, g: 191, b: 36, a: 1.0)
            case .danger:
                return isLightTheme
                    ? DashColor(r: 220, g: 38, b: 38, a: 1.0)
                    : DashColor(r: 248, g: 113, b: 113, a: 1.0)
            case .muted:
                return isLightTheme
                    ? DashColor(r: 92, g: 104, b: 120, a: 1.0)
                    : DashColor(r: 168, g: 182, b: 204, a: 0.92)
            }
        }()
        let textColor = isLightTheme
            ? DashColor(r: 22, g: 28, b: 38, a: 1.0)
            : DashColor(r: 238, g: 244, b: 252, a: 1.0)

        canvas.save()
        canvas.drawSolidCard(rect: rect, fill: surfaceFill, stroke: surfaceStroke, radius: 11.0)
        canvas.fillCircle(cx: rect.minX + 10.0, cy: rect.midY, radius: 3.0, color: accentColor)
        canvas.drawText(
            text: label,
            x: rect.minX + 18.0,
            y: rect.midY,
            size: 10.0,
            weight: .semibold,
            color: tone == .danger ? accentColor : textColor,
            align: .left,
            monoDigits: true
        )
        canvas.restore()
    }
}

// MARK: - Target Arrival SOC Reverse Solver Global Overlay Hook

/// Thread-safe global toggle, target SOC preference, and read-only cache for the
/// navigation target-SOC reverse solver overlay.
/// Strictly decoupled from `GlobalNavigationEnergyOverlay` so enabling/disabling or
/// changing target SOC never interferes with forward arrival-SOC prediction or review.
public enum GlobalNavigationTargetSocOverlay {
    private static let lock = NSLock()
    private static var _isEnabled: Bool = false
    private static var _targetArrivalSocPercent: Double = 20.0
    private static var _cachedEcoSpeedReport: EcoSpeedAnalyticsReport? = nil
    private static var _latestEvaluation: NavigationTargetSocEvaluation? = nil
    private static var _configRevision: UInt64 = 0

    public static var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set {
            lock.withLock {
                if _isEnabled != newValue {
                    _isEnabled = newValue
                    _configRevision &+= 1
                    if !newValue {
                        _latestEvaluation = nil
                    }
                }
            }
        }
    }

    /// Desired arrival SOC percentage (clamped to `[minTargetSocPercent, maxTargetSocPercent]`, default 20%).
    public static var targetArrivalSocPercent: Double {
        get { lock.withLock { _targetArrivalSocPercent } }
        set {
            let cfg = NavigationTargetSocConfig.default
            let raw = newValue.isFinite ? newValue : 20.0
            let clamped = min(cfg.maxTargetSocPercent, max(cfg.minTargetSocPercent, raw))
            lock.withLock {
                if abs(_targetArrivalSocPercent - clamped) > 1e-6 {
                    _targetArrivalSocPercent = clamped
                    _configRevision &+= 1
                }
            }
        }
    }

    /// Optional read-only eco-speed analytics report cached for cruise-speed suggestions.
    public static var cachedEcoSpeedReport: EcoSpeedAnalyticsReport? {
        get { lock.withLock { _cachedEcoSpeedReport } }
        set {
            lock.withLock {
                _cachedEcoSpeedReport = newValue
                _configRevision &+= 1
            }
        }
    }

    /// Latest solved target-SOC budget evaluation for UI/HUD read-only consumption.
    public static var latestEvaluation: NavigationTargetSocEvaluation? {
        get { lock.withLock { _latestEvaluation } }
        set { lock.withLock { _latestEvaluation = newValue } }
    }

    /// Combined invalidation revision uniting `GlobalNavigationEnergyOverlay.contextRevision`
    /// with target-SOC settings/eco-report revisions.
    public static var combinedContextRevision: UInt64 {
        let localRev = lock.withLock { _configRevision }
        return GlobalNavigationEnergyOverlay.contextRevision &+ localRev
    }

    public static func bumpConfigRevision() {
        lock.withLock { _configRevision &+= 1 }
    }

    public static func resetSessionCache() {
        lock.withLock {
            _latestEvaluation = nil
            _configRevision &+= 1
        }
    }

    /// Compact cast-HUD pill text (minimalist so it never obscures speed, turn guidance, or existing overlays).
    public static func compactPillText(for evaluation: NavigationTargetSocEvaluation) -> (text: String, tone: NavigationEnergyOverlayState.PillTone)? {
        guard let text = evaluation.compactDashboardHint else { return nil }
        let tone: NavigationEnergyOverlayState.PillTone
        switch evaluation.status {
        case .normal:
            tone = .safe
        case .nearBudget:
            tone = .warning
        case .overBudget, .unreachable:
            tone = .danger
        case .insufficientData:
            tone = .muted
        }
        return (text, tone)
    }
}


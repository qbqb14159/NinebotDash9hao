import Foundation

/// 推流帧率与「等红灯低帧排空」控制器：
/// - 默认 15 FPS 超低延迟节奏
/// - 车速接近 0 且电门无输出超过 2 秒时，自动降到 2 FPS 帮车机排空解码缓冲
/// - 一旦拧电门（功率变化）、车轮转动、G 值变化或导航转向变化，毫秒级瞬间恢复满帧
public struct StreamCadenceController: Sendable {
    public struct FrameDecision: Equatable, Sendable {
        public let shouldEmit: Bool
        public let shouldForceKeyframe: Bool

        public init(shouldEmit: Bool, shouldForceKeyframe: Bool) {
            self.shouldEmit = shouldEmit
            self.shouldForceKeyframe = shouldForceKeyframe
        }
    }

    public var activeFPS: Int
    public var idleFPS: Int
    public var idleDrainEnabled: Bool

    private struct NavSignature: Equatable, Sendable {
        let isNavigating: Bool
        let maneuver: ManeuverType
        let turnDistanceBucket: Int
        let displayMode: NavDisplayMode
        let showNavWindow: Bool
    }

    private struct ThemeSignature: Equatable, Sendable {
        let themeStyle: HUDThemeStyle
        let safeAreaMode: HUDSafeAreaMode
        let showPowerWaveformCard: Bool
    }

    private var stationarySince: TimeInterval?
    private var lastFrameSentAt: TimeInterval = -.infinity
    private var lastNavSignature: NavSignature?
    private var lastThemeSignature: ThemeSignature?

    public private(set) var isIdleDraining: Bool = false

    public init(activeFPS: Int = 20, idleFPS: Int = 2, idleDrainEnabled: Bool = true) {
        self.activeFPS = max(5, activeFPS)
        self.idleFPS = max(1, idleFPS)
        self.idleDrainEnabled = idleDrainEnabled
    }

    public mutating func reset() {
        stationarySince = nil
        lastFrameSentAt = -.infinity
        lastNavSignature = nil
        lastThemeSignature = nil
        isIdleDraining = false
    }

    public mutating func shouldEmitFrame(now: TimeInterval, state: HUDRenderState) -> Bool {
        evaluateFrame(now: now, state: state, forceImmediate: false).shouldEmit
    }

    public mutating func evaluateFrame(
        now: TimeInterval,
        state: HUDRenderState,
        forceImmediate: Bool = false
    ) -> FrameDecision {
        let dist = state.navState.distanceToTurnMeters.finiteOr(0)
        let bucket = dist < 10 ? 0 : (dist < 1000 ? (dist / 5.0).safeRoundedInt() : (dist / 100.0).safeRoundedInt() + 1000)
        let navSig = NavSignature(
            isNavigating: state.navState.isNavigating,
            maneuver: state.navState.maneuver,
            turnDistanceBucket: bucket,
            displayMode: state.navDisplayMode,
            showNavWindow: state.shouldShowNavWindow
        )
        let navChanged = (lastNavSignature != nil && lastNavSignature != navSig)
        lastNavSignature = navSig

        let themeSig = ThemeSignature(
            themeStyle: state.themeStyle,
            safeAreaMode: state.safeAreaMode,
            showPowerWaveformCard: state.showPowerWaveformCard
        )
        let themeChanged = (lastThemeSignature != nil && lastThemeSignature != themeSig)
        lastThemeSignature = themeSig

        let wasIdleDraining = isIdleDraining
        let isActiveMotion = state.speedKmh >= 0.8
            || abs(state.powerWatts ?? 0) >= 60
            || abs(state.longitudinalG) >= 0.06
            || state.isRedline
            || state.sweepProgress < 1.0
            || navChanged
            || themeChanged

        if !idleDrainEnabled || isActiveMotion {
            stationarySince = nil
            isIdleDraining = false
        } else {
            if stationarySince == nil {
                stationarySince = now
            } else if let since = stationarySince, (now - since) >= 2.0 {
                isIdleDraining = true
            }
        }

        let wokeFromIdle = wasIdleDraining && !isIdleDraining
        let targetFPS = isIdleDraining ? idleFPS : activeFPS
        let interval = 1.0 / Double(max(1, targetFPS))
        if forceImmediate || themeChanged || navChanged || wokeFromIdle || (now - lastFrameSentAt) >= interval - 0.0015 {
            lastFrameSentAt = now
            return FrameDecision(shouldEmit: true, shouldForceKeyframe: themeChanged)
        }
        return FrameDecision(shouldEmit: false, shouldForceKeyframe: false)
    }
}

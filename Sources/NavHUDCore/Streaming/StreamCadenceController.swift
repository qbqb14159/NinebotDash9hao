import Foundation

/// 推流帧率与「等红灯低帧排空」控制器：
/// - 默认 15 FPS 超低延迟节奏
/// - 车速接近 0 且电门无输出超过 2 秒时，自动降到 2 FPS 帮车机排空解码缓冲
/// - 一旦拧电门（功率变化）、车轮转动、G 值变化或导航转向变化，毫秒级瞬间恢复满帧
public struct StreamCadenceController: Sendable {
    public var activeFPS: Int
    public var idleFPS: Int
    public var idleDrainEnabled: Bool

    private var stationarySince: TimeInterval?
    private var lastFrameSentAt: TimeInterval = -.infinity
    private var lastNavSignature: String = ""

    public private(set) var isIdleDraining: Bool = false

    public init(activeFPS: Int = 15, idleFPS: Int = 2, idleDrainEnabled: Bool = true) {
        self.activeFPS = max(5, activeFPS)
        self.idleFPS = max(1, idleFPS)
        self.idleDrainEnabled = idleDrainEnabled
    }

    public mutating func reset() {
        stationarySince = nil
        lastFrameSentAt = -.infinity
        lastNavSignature = ""
        isIdleDraining = false
    }

    public mutating func shouldEmitFrame(now: TimeInterval, state: HUDRenderState) -> Bool {
        let navSig = "\(state.navState.isNavigating)-\(state.navState.maneuver.rawValue)-\(state.navState.formattedTurnDistance)-\(state.navDisplayMode.rawValue)"
        let navChanged = !lastNavSignature.isEmpty && navSig != lastNavSignature
        lastNavSignature = navSig

        let isActiveMotion = state.speedKmh >= 0.8
            || abs(state.powerWatts ?? 0) >= 60
            || abs(state.longitudinalG) >= 0.06
            || state.isRedline
            || navChanged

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

        let targetFPS = isIdleDraining ? idleFPS : activeFPS
        let interval = 1.0 / Double(max(1, targetFPS))
        if navChanged || (now - lastFrameSentAt) >= interval - 0.002 {
            lastFrameSentAt = now
            return true
        }
        return false
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// 描述每个底图源的官方许可边界与离线能力声明（严格区分受限在线源与本地离线包）。
public struct MapTileProviderOfflineCapability: Equatable, Sendable {
    public let mode: MapTileProviderMode
    public let supportsPersistentOfflineCache: Bool
    public let requiresNetwork: Bool
    /// 离线源缺图时严禁静默回退在线拉取或外发位置。
    public let allowsSilentNetworkFallback: Bool
    public let badgeText: String
    public let cacheScopeSummary: String
    public let licenseNotice: String
    public let offlineNavigationDisclaimer: String

    public static let standardOfflineNavDisclaimer =
        "离线底图仅提供无网络时的地图背景，不等于完整离线导航；目的地搜索与偏航重算仍需联网。"

    public static func capability(for mode: MapTileProviderMode) -> MapTileProviderOfflineCapability {
        switch mode {
        case .amapHD:
            return MapTileProviderOfflineCapability(
                mode: .amapHD,
                supportsPersistentOfflineCache: false,
                requiresNetwork: true,
                allowsSilentNetworkFallback: false,
                badgeText: "仅在线 · 不可持久离线缓存",
                cacheScopeSummary: "仅保留当前会话临时内存缓存（最多 24 格底图 + 64 张子瓦片 LRU 及 1 格边缘邻近预取），退出或切源后清空。",
                licenseNotice: "高清高德 2x 瓦片非官方离线缓存接口，受服务条款限制不支持沿途批量抓取或持久化离线存储。",
                offlineNavigationDisclaimer: standardOfflineNavDisclaimer
            )
        case .amapStatic:
            return MapTileProviderOfflineCapability(
                mode: .amapStatic,
                supportsPersistentOfflineCache: false,
                requiresNetwork: true,
                allowsSilentNetworkFallback: false,
                badgeText: "仅在线 · 不可持久离线缓存",
                cacheScopeSummary: "仅保留当前会话临时内存缓存（最多 24 格 LRU 及 1 格边缘邻近预取），不落盘保存。",
                licenseNotice: "高德开放平台静态图 Web 服务协议禁止直接存储、持久缓存或批量抓取地图图片，仅限按需实时展示。",
                offlineNavigationDisclaimer: standardOfflineNavDisclaimer
            )
        case .appleMaps:
            return MapTileProviderOfflineCapability(
                mode: .appleMaps,
                supportsPersistentOfflineCache: false,
                requiresNetwork: true,
                allowsSilentNetworkFallback: false,
                badgeText: "仅有限临时缓存 · 无第三方离线库",
                cacheScopeSummary: "仅使用 Apple MapKit 系统托管与当前渲染会话必需的有限临时缓存（内存最多 24 格），不构建持久化离线底图库。",
                licenseNotice: "Apple MapKit 许可仅允许当前渲染会话所必需的有限临时缓存，不提供第三方 App 持久化沿途离线底图下载或读取系统「地图」离线包的接口。",
                offlineNavigationDisclaimer: standardOfflineNavDisclaimer
            )
        case .localMBTiles:
            return MapTileProviderOfflineCapability(
                mode: .localMBTiles,
                supportsPersistentOfflineCache: true,
                requiresNetwork: false,
                allowsSilentNetworkFallback: false,
                badgeText: "支持断网离线底图",
                cacheScopeSummary: "从您自行导入的本地合法 MBTiles 栅格包（PNG/JPEG/WebP）只读渲染，支持沿途有界滚动预热、限额与 LRU 淘汰；不修改原始导入包。",
                licenseNotice: "仅读取本地已导入包；若路线超出包覆盖范围或缺少瓦片，将明确提示并降级为矢量路线，绝不静默联网或外发位置。",
                offlineNavigationDisclaimer: standardOfflineNavDisclaimer
            )
        }
    }
}

/// 被动记录近期真实业务网络请求（底图或算路）结果；绝不发起额外外部探测请求。
public struct MapOnlineRequestObservation: Equatable, Sendable {
    public let succeeded: Bool
    public let uptimeSec: Double
    public let errorCategory: String?

    public init(succeeded: Bool, uptimeSec: Double, errorCategory: String? = nil) {
        self.succeeded = succeeded
        self.uptimeSec = uptimeSec
        self.errorCategory = errorCategory
    }
}

/// 网络路径代次指纹：任意一项变化均视为切换了网络路径，必须清空旧路径的成功/失败观测，避免蜂窝成功污染无网 Wi-Fi。
public struct MapNetworkPathFingerprint: Equatable, Sendable {
    public let pathSatisfied: Bool
    public let usesWifi: Bool
    public let usesCellular: Bool
    public let wifiIPv4: String?
    public let configuredDashboardTargetIP: String?

    public init(
        pathSatisfied: Bool,
        usesWifi: Bool,
        usesCellular: Bool,
        wifiIPv4: String?,
        configuredDashboardTargetIP: String?
    ) {
        self.pathSatisfied = pathSatisfied
        self.usesWifi = usesWifi
        self.usesCellular = usesCellular
        self.wifiIPv4 = wifiIPv4?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.configuredDashboardTargetIP = configuredDashboardTargetIP?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 来自系统 `NWPath` 与本地接口/仪表连接状态的纯值快照（完全离线可单测，零外部探活）。
public struct MapNetworkPathSnapshot: Equatable, Sendable {
    public let pathSatisfied: Bool
    public let usesWifi: Bool
    public let usesCellular: Bool
    public let isExpensive: Bool
    public let isConstrained: Bool
    public let wifiIPv4: String?
    public let configuredDashboardTargetIP: String?
    public let isDashboardStreamActive: Bool
    public let isVehicleBLEConnected: Bool
    public let nowUptimeSec: Double
    public let recentObservation: MapOnlineRequestObservation?
    public let consecutiveOnlineFailures: Int

    public init(
        pathSatisfied: Bool,
        usesWifi: Bool,
        usesCellular: Bool,
        isExpensive: Bool = false,
        isConstrained: Bool = false,
        wifiIPv4: String? = nil,
        configuredDashboardTargetIP: String? = nil,
        isDashboardStreamActive: Bool = false,
        isVehicleBLEConnected: Bool = false,
        nowUptimeSec: Double = 0,
        recentObservation: MapOnlineRequestObservation? = nil,
        consecutiveOnlineFailures: Int = 0
    ) {
        self.pathSatisfied = pathSatisfied
        self.usesWifi = usesWifi
        self.usesCellular = usesCellular
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.wifiIPv4 = wifiIPv4
        self.configuredDashboardTargetIP = configuredDashboardTargetIP
        self.isDashboardStreamActive = isDashboardStreamActive
        self.isVehicleBLEConnected = isVehicleBLEConnected
        self.nowUptimeSec = nowUptimeSec
        self.recentObservation = recentObservation
        self.consecutiveOnlineFailures = consecutiveOnlineFailures
    }

    public var pathFingerprint: MapNetworkPathFingerprint {
        MapNetworkPathFingerprint(
            pathSatisfied: pathSatisfied,
            usesWifi: usesWifi,
            usesCellular: usesCellular,
            wifiIPv4: wifiIPv4,
            configuredDashboardTargetIP: configuredDashboardTargetIP
        )
    }
}

/// 网络与仪表热点真实状态分类：严禁仅凭 `NWPath.satisfied` 断言互联网可用，严禁将仪表热点误判为可联网 Wi-Fi。
public enum MapNetworkConnectivityState: Equatable, Sendable {
    case offline
    case dashboardHotspotNoInternet(subnetSummary: String)
    case dashboardHotspotWithCellularFallback(subnetSummary: String)
    case wifiInternetConfirmed
    case wifiPendingVerification
    case wifiDegradedOrUnreachable(recentErrorCategory: String)
    case cellularOnly
    case cellularDegraded(recentErrorCategory: String)

    /// 是否已确认当前处于「有互联网连接的非仪表 Wi-Fi」。
    public var isConfirmedInternetWifi: Bool {
        if case .wifiInternetConfirmed = self { return true }
        return false
    }

    /// 是否处于九号/极核仪表本地热点。
    public var isDashboardHotspot: Bool {
        switch self {
        case .dashboardHotspotNoInternet, .dashboardHotspotWithCellularFallback:
            return true
        default:
            return false
        }
    }

    /// 是否处于弱网或断网受限状态。
    public var isOfflineOrDegraded: Bool {
        switch self {
        case .offline, .dashboardHotspotNoInternet, .wifiDegradedOrUnreachable, .cellularDegraded:
            return true
        default:
            return false
        }
    }

    public var shortLabel: String {
        switch self {
        case .offline:
            return "无网络连接"
        case .dashboardHotspotNoInternet:
            return "仪表热点（无互联网）"
        case .dashboardHotspotWithCellularFallback:
            return "仪表热点（蜂窝回落）"
        case .wifiInternetConfirmed:
            return "可用 Wi-Fi（已验证）"
        case .wifiPendingVerification:
            return "已连 Wi-Fi（连通待验证）"
        case .wifiDegradedOrUnreachable:
            return "Wi-Fi 弱网/不可达"
        case .cellularOnly:
            return "蜂窝数据网络"
        case .cellularDegraded:
            return "蜂窝弱网/受限"
        }
    }

    public var detailDescription: String {
        switch self {
        case .offline:
            return "当前设备无可用网络；在线底图与偏航重算暂不可用，若已选用本地 MBTiles 离线包可在覆盖范围内继续显示底图。"
        case .dashboardHotspotNoInternet(let subnet):
            return "当前 Wi-Fi 位于仪表投屏热点（\(subnet)），不具备互联网访问能力，不会被误判为可联网 Wi-Fi。"
        case .dashboardHotspotWithCellularFallback(let subnet):
            return "当前 Wi-Fi 位于仪表投屏热点（\(subnet)），非可联网 Wi-Fi；在线请求将依赖蜂窝数据回落。"
        case .wifiInternetConfirmed:
            return "当前连接非仪表 Wi-Fi，且当前路径近期真实网络请求已确认互联网可达。"
        case .wifiPendingVerification:
            return "已连接非仪表 Wi-Fi，系统报告链路就绪，但当前路径尚未有近期真实网络请求验证互联网可达（未发起额外探活）。"
        case .wifiDegradedOrUnreachable(let cat):
            return "当前 Wi-Fi 近期在线底图/算路请求异常（\(cat)），互联网可能不可用或处于弱网；投屏渲染已非阻塞降级。"
        case .cellularOnly:
            return "当前通过蜂窝数据联网，非 Wi-Fi 连接。"
        case .cellularDegraded(let cat):
            return "当前蜂窝网络近期请求异常（\(cat)），在线底图已自动降级以保障投屏流畅。"
        }
    }
}

/// 纯函数分类器：综合 `NWPath`、仪表子网/连接状态及当前路径的被动真实请求回执，绝不发起外部网络探测。
public enum MapNetworkReachabilityClassifier {
    /// 被动请求观测有效窗口（秒）。
    public static let observationFreshWindowSeconds: Double = 180.0

    public static func classify(_ snapshot: MapNetworkPathSnapshot) -> MapNetworkConnectivityState {
        let detectedHotspot = detectConfirmedDashboardHotspot(snapshot)

        if let hotspotSubnet = detectedHotspot {
            if snapshot.pathSatisfied && snapshot.usesCellular {
                return .dashboardHotspotWithCellularFallback(subnetSummary: hotspotSubnet)
            }
            return .dashboardHotspotNoInternet(subnetSummary: hotspotSubnet)
        }

        guard snapshot.pathSatisfied else {
            return .offline
        }

        let freshObs: MapOnlineRequestObservation? = {
            guard let obs = snapshot.recentObservation else { return nil }
            let age = snapshot.nowUptimeSec - obs.uptimeSec
            guard age >= -1.0, age <= observationFreshWindowSeconds else { return nil }
            return obs
        }()

        if snapshot.usesWifi {
            if let obs = freshObs {
                if obs.succeeded && snapshot.consecutiveOnlineFailures == 0 {
                    return .wifiInternetConfirmed
                }
                if !obs.succeeded || snapshot.consecutiveOnlineFailures > 0 {
                    return .wifiDegradedOrUnreachable(recentErrorCategory: obs.errorCategory ?? "network_degraded")
                }
            }
            // 不能仅凭 NWPath.satisfied 断言互联网可用；观测过期后也自然回落为待验证
            return .wifiPendingVerification
        }

        if snapshot.usesCellular {
            if let obs = freshObs, !obs.succeeded {
                return .cellularDegraded(recentErrorCategory: obs.errorCategory ?? "network_degraded")
            }
            if snapshot.isConstrained {
                return .cellularDegraded(recentErrorCategory: "constrained_network")
            }
            return .cellularOnly
        }

        return .offline
    }

    private static func detectConfirmedDashboardHotspot(_ snapshot: MapNetworkPathSnapshot) -> String? {
        guard let wifiIP = snapshot.wifiIPv4?.trimmingCharacters(in: .whitespacesAndNewlines),
              !wifiIP.isEmpty else {
            return nil
        }

        if let detected = LocalNetworkAddress.detectDashboardWiFi(
            wifiIP: wifiIP,
            configuredTargetIP: snapshot.configuredDashboardTargetIP
        ) {
            if detected.isUnambiguousDashboardSubnet {
                return detected.gatewayIP
            }
            if snapshot.isDashboardStreamActive || snapshot.isVehicleBLEConnected {
                return detected.gatewayIP
            }
        }

        if snapshot.isDashboardStreamActive || snapshot.isVehicleBLEConnected {
            if wifiIP.hasPrefix("192.168.0.") && wifiIP != "192.168.0.1" {
                return "192.168.0.1"
            }
            if wifiIP.hasPrefix("192.168.43.") && wifiIP != "192.168.43.1" {
                return "192.168.43.1"
            }
        }

        return nil
    }
}

/// 线程安全的网络路径换代跟踪器：
/// - 任何网络路径指纹变化（蜂窝↔Wi-Fi、切换子网、断网重连）立即换代并清空旧观测，杜绝跨路径误判；
/// - 仅接受属于当前路径代次且真正发出网络请求的回执（缓存命中不证明联网）；
/// - 投屏/BLE 连接状态变化时立即重算歧义子网的仪表热点判定；
/// - 随时间推进自动过期旧观测。
public final class MapNetworkReachabilityTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var pathEpoch: UInt64 = 1
    private var lastSnapshot = MapNetworkPathSnapshot(pathSatisfied: false, usesWifi: false, usesCellular: false)
    private var recentObservation: MapOnlineRequestObservation?
    private var consecutiveFailures: Int = 0
    private var observationPathEpoch: UInt64 = 0

    public init() {}

    public var currentPathEpoch: UInt64 {
        lock.withLock { pathEpoch }
    }

    @discardableResult
    public func updatePath(
        pathSatisfied: Bool,
        usesWifi: Bool,
        usesCellular: Bool,
        isExpensive: Bool,
        isConstrained: Bool,
        wifiIPv4: String?,
        configuredDashboardTargetIP: String?,
        isDashboardStreamActive: Bool,
        isVehicleBLEConnected: Bool,
        nowUptimeSec: Double
    ) -> MapNetworkConnectivityState {
        lock.withLock {
            let newFP = MapNetworkPathFingerprint(
                pathSatisfied: pathSatisfied,
                usesWifi: usesWifi,
                usesCellular: usesCellular,
                wifiIPv4: wifiIPv4,
                configuredDashboardTargetIP: configuredDashboardTargetIP
            )
            if newFP != lastSnapshot.pathFingerprint {
                pathEpoch &+= 1
                recentObservation = nil
                consecutiveFailures = 0
                observationPathEpoch = 0
            }
            let effectiveObs: MapOnlineRequestObservation? = (observationPathEpoch == pathEpoch) ? recentObservation : nil
            let effectiveFailures: Int = (observationPathEpoch == pathEpoch) ? consecutiveFailures : 0
            lastSnapshot = MapNetworkPathSnapshot(
                pathSatisfied: pathSatisfied,
                usesWifi: usesWifi,
                usesCellular: usesCellular,
                isExpensive: isExpensive,
                isConstrained: isConstrained,
                wifiIPv4: wifiIPv4,
                configuredDashboardTargetIP: configuredDashboardTargetIP,
                isDashboardStreamActive: isDashboardStreamActive,
                isVehicleBLEConnected: isVehicleBLEConnected,
                nowUptimeSec: nowUptimeSec,
                recentObservation: effectiveObs,
                consecutiveOnlineFailures: effectiveFailures
            )
            return MapNetworkReachabilityClassifier.classify(lastSnapshot)
        }
    }

    @discardableResult
    public func updateDashboardLinkState(
        isDashboardStreamActive: Bool,
        isVehicleBLEConnected: Bool,
        nowUptimeSec: Double
    ) -> MapNetworkConnectivityState {
        lock.withLock {
            let effectiveObs: MapOnlineRequestObservation? = (observationPathEpoch == pathEpoch) ? recentObservation : nil
            let effectiveFailures: Int = (observationPathEpoch == pathEpoch) ? consecutiveFailures : 0
            lastSnapshot = MapNetworkPathSnapshot(
                pathSatisfied: lastSnapshot.pathSatisfied,
                usesWifi: lastSnapshot.usesWifi,
                usesCellular: lastSnapshot.usesCellular,
                isExpensive: lastSnapshot.isExpensive,
                isConstrained: lastSnapshot.isConstrained,
                wifiIPv4: lastSnapshot.wifiIPv4,
                configuredDashboardTargetIP: lastSnapshot.configuredDashboardTargetIP,
                isDashboardStreamActive: isDashboardStreamActive,
                isVehicleBLEConnected: isVehicleBLEConnected,
                nowUptimeSec: nowUptimeSec,
                recentObservation: effectiveObs,
                consecutiveOnlineFailures: effectiveFailures
            )
            return MapNetworkReachabilityClassifier.classify(lastSnapshot)
        }
    }

    /// 仅接受真正发起网络请求且归属当前路径代次（`requestPathEpoch`）的观测回执。
    /// 若在请求期间切换了网络路径（epoch 不一致）或请求为缓存命中/离线源，则忽略该回执。
    @discardableResult
    public func recordNetworkRequestOutcome(
        succeeded: Bool,
        uptimeSec: Double,
        errorCategory: String?,
        requestPathEpoch: UInt64,
        performedRealNetworkRequest: Bool
    ) -> MapNetworkConnectivityState {
        lock.withLock {
            guard performedRealNetworkRequest, requestPathEpoch == pathEpoch else {
                let refreshed = MapNetworkPathSnapshot(
                    pathSatisfied: lastSnapshot.pathSatisfied,
                    usesWifi: lastSnapshot.usesWifi,
                    usesCellular: lastSnapshot.usesCellular,
                    isExpensive: lastSnapshot.isExpensive,
                    isConstrained: lastSnapshot.isConstrained,
                    wifiIPv4: lastSnapshot.wifiIPv4,
                    configuredDashboardTargetIP: lastSnapshot.configuredDashboardTargetIP,
                    isDashboardStreamActive: lastSnapshot.isDashboardStreamActive,
                    isVehicleBLEConnected: lastSnapshot.isVehicleBLEConnected,
                    nowUptimeSec: uptimeSec,
                    recentObservation: (observationPathEpoch == pathEpoch) ? recentObservation : nil,
                    consecutiveOnlineFailures: (observationPathEpoch == pathEpoch) ? consecutiveFailures : 0
                )
                lastSnapshot = refreshed
                return MapNetworkReachabilityClassifier.classify(refreshed)
            }

            recentObservation = MapOnlineRequestObservation(
                succeeded: succeeded,
                uptimeSec: uptimeSec,
                errorCategory: errorCategory
            )
            observationPathEpoch = pathEpoch
            if succeeded {
                consecutiveFailures = 0
            } else {
                consecutiveFailures += 1
            }
            lastSnapshot = MapNetworkPathSnapshot(
                pathSatisfied: lastSnapshot.pathSatisfied,
                usesWifi: lastSnapshot.usesWifi,
                usesCellular: lastSnapshot.usesCellular,
                isExpensive: lastSnapshot.isExpensive,
                isConstrained: lastSnapshot.isConstrained,
                wifiIPv4: lastSnapshot.wifiIPv4,
                configuredDashboardTargetIP: lastSnapshot.configuredDashboardTargetIP,
                isDashboardStreamActive: lastSnapshot.isDashboardStreamActive,
                isVehicleBLEConnected: lastSnapshot.isVehicleBLEConnected,
                nowUptimeSec: uptimeSec,
                recentObservation: recentObservation,
                consecutiveOnlineFailures: consecutiveFailures
            )
            return MapNetworkReachabilityClassifier.classify(lastSnapshot)
        }
    }

    public func currentState(at nowUptimeSec: Double) -> MapNetworkConnectivityState {
        lock.withLock {
            let snap = MapNetworkPathSnapshot(
                pathSatisfied: lastSnapshot.pathSatisfied,
                usesWifi: lastSnapshot.usesWifi,
                usesCellular: lastSnapshot.usesCellular,
                isExpensive: lastSnapshot.isExpensive,
                isConstrained: lastSnapshot.isConstrained,
                wifiIPv4: lastSnapshot.wifiIPv4,
                configuredDashboardTargetIP: lastSnapshot.configuredDashboardTargetIP,
                isDashboardStreamActive: lastSnapshot.isDashboardStreamActive,
                isVehicleBLEConnected: lastSnapshot.isVehicleBLEConnected,
                nowUptimeSec: nowUptimeSec,
                recentObservation: (observationPathEpoch == pathEpoch) ? recentObservation : nil,
                consecutiveOnlineFailures: (observationPathEpoch == pathEpoch) ? consecutiveFailures : 0
            )
            return MapNetworkReachabilityClassifier.classify(snap)
        }
    }
}

/// 底图加载器的只读运行状态快照（严格区分实时请求与邻格预取，以及部分缺图提示，绝不阻塞投屏）。
public struct MapTileProcessorRuntimeStatus: Equatable, Sendable {
    public let memoryCachedTileCount: Int
    public let inFlightRequestCount: Int
    public let cooldownCellCount: Int
    public let consecutiveFailures: Int
    public let lastSuccessUptime: Double?
    public let lastFailureUptime: Double?
    public let lastFailureCategory: String?
    /// 实时当前位置离线缺图次数（与邻格预取分离，不重复计数）。
    public let offlineMissingCount: Int
    /// 邻格预取离线缺图次数。
    public let prefetchOfflineMissingCount: Int
    /// 实时当前位置离线缺图或部分缺图提示（绝不被邻格预取成功误清除）。
    public let lastOfflineMissingReason: String?
    /// 最近一次实时命中时的边缘缺失子瓦片数（>0 表示仅部分覆盖）。
    public let lastPartialCoverageMissingSubTiles: Int

    public init(
        memoryCachedTileCount: Int = 0,
        inFlightRequestCount: Int = 0,
        cooldownCellCount: Int = 0,
        consecutiveFailures: Int = 0,
        lastSuccessUptime: Double? = nil,
        lastFailureUptime: Double? = nil,
        lastFailureCategory: String? = nil,
        offlineMissingCount: Int = 0,
        prefetchOfflineMissingCount: Int = 0,
        lastOfflineMissingReason: String? = nil,
        lastPartialCoverageMissingSubTiles: Int = 0
    ) {
        self.memoryCachedTileCount = memoryCachedTileCount
        self.inFlightRequestCount = inFlightRequestCount
        self.cooldownCellCount = cooldownCellCount
        self.consecutiveFailures = consecutiveFailures
        self.lastSuccessUptime = lastSuccessUptime
        self.lastFailureUptime = lastFailureUptime
        self.lastFailureCategory = lastFailureCategory
        self.offlineMissingCount = offlineMissingCount
        self.prefetchOfflineMissingCount = prefetchOfflineMissingCount
        self.lastOfflineMissingReason = lastOfflineMissingReason
        self.lastPartialCoverageMissingSubTiles = lastPartialCoverageMissingSubTiles
    }

    public var isDegraded: Bool {
        consecutiveFailures > 0 || offlineMissingCount > 0 || lastPartialCoverageMissingSubTiles > 0
    }
}

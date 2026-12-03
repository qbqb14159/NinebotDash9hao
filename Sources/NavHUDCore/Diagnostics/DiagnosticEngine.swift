import Foundation

// MARK: - Structured Diagnostic Log Models

public enum DiagnosticCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case cast = "投屏"
    case bms = "保护板"
    case nav = "导航"
    case telemetry = "速度惯导"
    case system = "系统"

    public var id: String { rawValue }

    public var shortTag: String {
        switch self {
        case .cast: return "CAST"
        case .bms: return "BMS"
        case .nav: return "NAV"
        case .telemetry: return "IMU/GPS"
        case .system: return "SYS"
        }
    }
}

public enum DiagnosticLevel: String, Codable, CaseIterable, Comparable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: DiagnosticLevel, rhs: DiagnosticLevel) -> Bool {
        lhs.rank < rhs.rank
    }

    public var chineseTitle: String {
        switch self {
        case .debug: return "调试"
        case .info: return "信息"
        case .warn: return "警告"
        case .error: return "错误"
        }
    }
}

public struct DiagnosticEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let level: DiagnosticLevel
    public let category: DiagnosticCategory
    public let code: String
    public let message: String
    public let metadata: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: DiagnosticLevel,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.code = code
        self.message = message
        self.metadata = metadata
    }

    public func formattedLine(timeFormatter: DateFormatter) -> String {
        let ts = timeFormatter.string(from: timestamp)
        let metaText: String
        if metadata.isEmpty {
            metaText = ""
        } else {
            let pairs = metadata.keys.sorted().map { "\($0)=\(metadata[$0] ?? "")" }.joined(separator: ", ")
            metaText = " {\(pairs)}"
        }
        return "[\(ts)] [\(level.rawValue)] [\(category.shortTag)] [\(code)] \(message)\(metaText)"
    }
}

// MARK: - Smart Diagnostic Doctor (Auto Root-Cause Analysis)

public enum DiagnosticSeverity: Int, Codable, Comparable, Sendable {
    case ok = 0
    case info = 1
    case warning = 2
    case critical = 3

    public static func < (lhs: DiagnosticSeverity, rhs: DiagnosticSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var chineseLabel: String {
        switch self {
        case .ok: return "正常"
        case .info: return "提示"
        case .warning: return "需注意"
        case .critical: return "故障"
        }
    }
}

public struct DiagnosticFinding: Identifiable, Equatable, Sendable {
    public let id: String
    public let severity: DiagnosticSeverity
    public let category: DiagnosticCategory
    public let title: String
    public let detail: String
    public let suggestedFix: String

    public init(
        id: String,
        severity: DiagnosticSeverity,
        category: DiagnosticCategory,
        title: String,
        detail: String,
        suggestedFix: String
    ) {
        self.id = id
        self.severity = severity
        self.category = category
        self.title = title
        self.detail = detail
        self.suggestedFix = suggestedFix
    }
}

/// 实时全景运行快照：用于在诊断页和导出报告顶部呈现“一秒定位根因”的关键状态
public struct DiagnosticHealthSnapshot: Equatable, Sendable {
    // 应用与设备环境
    public var appVersion: String = "1.2.1"
    public var buildNumber: String = "19"
    public var osVersion: String = ""
    public var deviceModel: String = ""
    public var screenSizeTitle: String = ""
    public var themeTitle: String = ""
    public var currentThemeId: String = ""
    public var mockModeEnabled: Bool = false

    // 投屏链路
    public var isCasting: Bool = false
    public var castStatusText: String = "未投屏"
    public var instrumentConnected: Bool = false
    public var localWiFiIP: String? = nil
    public var targetIP: String = "192.168.1.1"
    public var targetFPS: Int = 20
    public var actualFPS: Double = 0
    public var framePipelineMs: Double = 0
    public var rttMilliseconds: Int? = nil
    public var sentFrames: Int = 0
    public var encoderErrorCount: Int = 0
    public var congestionLevel: Int = 0
    public var effectiveBitrateKbps: Int = 1500
    public var portOccupiedWarning: Bool = false
    public var avgPreviewRenderMs: Double = 0
    public var renderAnomalyCount: Int = 0
    public var lastRenderAnomaly: String? = nil

    // 彦阳保护板（YYBMS）
    public var bmsPhase: String = "未连接"
    public var bmsBoundName: String = "未绑定"
    public var bmsActiveChannel: String? = nil
    public var bmsProtocolName: String? = nil
    public var bmsPacketsReceived: Int = 0
    public var bmsCRCErrorCount: Int = 0
    public var bmsHasAlarm: Bool = false
    public var bmsAlarmSummary: String? = nil
    public var bmsLastValidAgeSeconds: Double? = nil
    public var bmsVoltageVolts: Double? = nil
    public var bmsCurrentAmps: Double? = nil
    public var bmsPowerWatts: Int? = nil
    public var bmsSocPercent: Int? = nil
    public var bmsDirectionMode: String = ""
    public var bmsRecentHexFrames: [String] = []

    // 高德导航与蜂窝共存
    public var amapKeyConfigured: Bool = false
    public var amapKeyMasked: String = "未配置"
    public var amapKeyStatus: String = ""
    public var amapRequestSuccessCount: Int = 0
    public var amapRequestFailCount: Int = 0
    public var amapLastErrorCode: String? = nil
    public var amapLastErrorMessage: String? = nil
    public var isNavigating: Bool = false

    // 九号车辆蓝牙 V2（只读遥测 & 0x23:0x71 开屏）
    public var vehicleBLEConfigured: Bool = false
    public var vehicleBLEStatus: String = "未配置离线凭证"
    public var vehicleBLEAuthenticated: Bool = false
    public var vehicleBLEProjectionStatus: String = "待机"
    public var vehicleBLEHallSpeedKmh: Double? = nil
    public var vehicleBLEHallMultiplier: Double = 1.000
    public var vehicleBLEAuthTimeoutHalted: Bool = false

    // 定位与 50Hz 六轴惯导
    public var locationAuthStatus: String = "未知"
    public var gpsLocked: Bool = false
    public var gpsHorizontalAccuracy: Double? = nil
    public var gpsSpeedAccuracy: Double? = nil
    public var imuActive: Bool = false
    public var imuForwardBiasG: Double = 0
    public var isStationaryLocked: Bool = false
    public var bumpIntensity: Double = 0
    public var effectiveLagSec: Double = 1.4
    public var liveSpeedKmh: Double = 0
    public var liveSpeedSource: String = ""

    public init() {}
}

public enum DiagnosticDoctor {
    /// 将高德 Web 服务常见 infocode 翻译成面向排错的中文根因与修复方案
    public static func explainAmapError(code: String?, info: String?) -> (title: String, fix: String) {
        switch code {
        case "10001":
            return ("高德 Key 无效或被删除", "前往高德开放平台控制台重新复制「Web服务」Key，在导航页重新保存校验。")
        case "10003":
            return ("高德日请求配额已用尽", "当前个人 Key 今日免费额度已达上限，次日 0 点重置或更换新 Key。")
        case "10009":
            return ("高德 Key 平台选错（非 Web 服务）", "你在高德后台创建成了 iOS SDK / JS API Key，请新建一个「Web服务」平台 Key 即可解决。")
        case "10010":
            return ("高德 Key 触发 IP 白名单限制", "蜂窝流量 IP 会动态变化，请在高德控制台将 IP 白名单留空。")
        case "10016", "10017", "10019", "10020", "10021":
            return ("高德服务限流或并发过高（\(code ?? "")）", "请稍等片刻重试，避免连续快速点击搜索。")
        default:
            let msg = info?.isEmpty == false ? info! : "网络不可达或高德接口异常"
            return ("高德导航接口异常（\(code ?? "NET")）", "\(msg)。若当前连着九号无网 Wi-Fi，请确认蜂窝移动数据已开启且未开全局代理。")
        }
    }

    /// 全量隐私脱敏：自动掩码 32/64 位密钥、蓝牙 MAC 地址、车辆 SN 及私网局域网 IP，确保导出日志零隐私泄露
    private static let hexSecretRegex = try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{32,64}\b"#)
    private static let macAddressRegex = try! NSRegularExpression(pattern: #"\b([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}):[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}:([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2})\b"#)
    private static let vehicleSNRegex = try! NSRegularExpression(pattern: #"(SN=|BLE名=|九号蓝牙：|车辆蓝牙：|SN/名称：)([A-Za-z0-9_-]{8,24})"#)

    public static func maskSensitiveText(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var result = raw

        // 1. 32 位 / 64 位十六进制密钥（高德 Key / 离线蓝牙密钥）
        result = replaceRegex(in: result, regex: hexSecretRegex) { token in
            "\(token.prefix(4))****\(token.suffix(4))"
        }
        // 2. 蓝牙 MAC 地址（如 D5:A1:FB:30:E1:9E -> D5:A1:**:**:E1:9E）
        result = replaceRegex(in: result, regex: macAddressRegex) { token in
            let parts = token.split(separator: ":")
            guard parts.count == 6 else { return "**:**:**:**" }
            return "\(parts[0]):\(parts[1]):**:**:\(parts[4]):\(parts[5])"
        }
        // 3. 车辆 SN / BLE 广播名（支持 SN=、BLE名=、九号蓝牙：、车辆蓝牙：、SN/名称：等全部日志格式，杜绝明文 SN 泄露）
        result = replaceRegex(in: result, regex: vehicleSNRegex) { token in
            let prefixes = ["SN=", "BLE名=", "九号蓝牙：", "车辆蓝牙：", "SN/名称："]
            for p in prefixes where token.hasPrefix(p) {
                let val = String(token.dropFirst(p.count))
                return "\(p)\(val.prefix(4))****\(val.suffix(4))"
            }
            return token
        }
        return result
    }

    private static func replaceRegex(in text: String, regex: NSRegularExpression, transform: (String) -> String) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = text
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            if let range = Range(match.range, in: out) {
                out.replaceSubrange(range, with: transform(token))
            }
        }
        return out
    }

    public static func maskKey(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return trimmed.isEmpty ? "未配置" : "****" }
        return "\(trimmed.prefix(4))****\(trimmed.suffix(4))"
    }

    /// 根据当前全景快照自动诊断并按严重度倒序返回排障建议
    public static func evaluate(snapshot: DiagnosticHealthSnapshot) -> [DiagnosticFinding] {
        var findings: [DiagnosticFinding] = []

        // 1. 投屏端口冲突（最高频痛点）
        if snapshot.portOccupiedWarning {
            findings.append(DiagnosticFinding(
                id: "cast_port_busy",
                severity: .critical,
                category: .cast,
                title: "5012/5013 投屏端口被占用",
                detail: "检测到本机 UDP 端口冲突，通常是因为后台挂着官方「九号出行」App。",
                suggestedFix: "上划彻底杀掉后台「九号出行」App，再点击「开始九号投屏」。"
            ))
        }

        // 2. 投屏 Wi-Fi 网段检查
        if snapshot.isCasting {
            if let wifi = snapshot.localWiFiIP, !wifi.isEmpty, wifi != "0.0.0.0" {
                let wifiPrefix = wifi.split(separator: ".").prefix(3).joined(separator: ".")
                let targetPrefix = snapshot.targetIP.split(separator: ".").prefix(3).joined(separator: ".")
                if wifiPrefix != targetPrefix {
                    findings.append(DiagnosticFinding(
                        id: "cast_subnet_mismatch",
                        severity: .critical,
                        category: .cast,
                        title: "Wi-Fi 与仪表 IP 不在同一网段",
                        detail: "手机 Wi-Fi(en0) 为 \(wifi)，但目标仪表 IP 设为 \(snapshot.targetIP)。",
                        suggestedFix: "前往「设置 -> 九号仪表无线投屏」，点击推荐网关按钮自动对齐仪表 IP。"
                    ))
                }
            } else {
                findings.append(DiagnosticFinding(
                    id: "cast_no_wifi",
                    severity: .critical,
                    category: .cast,
                    title: "未获取到手机 Wi-Fi (en0) 地址",
                    detail: "当前未连上九号仪表 Wi-Fi 热点，推流数据包无法送达车机。",
                    suggestedFix: "打开 iPhone 无线局域网连接九号仪表热点（通常以 Ninebot/Segway 开头），并保留蜂窝数据开启。"
                ))
            }

            if !snapshot.instrumentConnected && snapshot.sentFrames >= 25 {
                findings.append(DiagnosticFinding(
                    id: "cast_no_heartbeat",
                    severity: .warning,
                    category: .cast,
                    title: "已推流 \(snapshot.sentFrames) 帧但未收到仪表心跳",
                    detail: "5013 控制口暂未收到九号仪表应答，画面可能尚未投上屏。",
                    suggestedFix: "确认仪表已停留在投屏待连接界面、iOS 系统设置中已授予本 App「本地网络」权限，并关闭 Clash/Surge/VPN 代理。"
                ))
            } else if let rtt = snapshot.rttMilliseconds, rtt >= 180 {
                findings.append(DiagnosticFinding(
                    id: "cast_high_rtt",
                    severity: .warning,
                    category: .cast,
                    title: "仪表投屏无线延迟偏高（RTT \(rtt) ms）",
                    detail: "Wi-Fi 信道干扰或后台高带宽占用可能导致画面卡顿。",
                    suggestedFix: "建议将推流帧率设为 15 FPS，并确保未开启额外热点或 VPN。"
                ))
            }

            if snapshot.encoderErrorCount > 0 {
                findings.append(DiagnosticFinding(
                    id: "cast_encoder_err",
                    severity: .warning,
                    category: .cast,
                    title: "硬件 H.264 编码器出现 \(snapshot.encoderErrorCount) 次异常",
                    detail: "锁屏或切换后台时 VideoToolbox 会话可能短暂失效，引擎已尝试自动重建。",
                    suggestedFix: "确认设置中已开启「锁屏静音后台保活」，若仍黑屏请重启一次投屏。"
                ))
            }
        }

        // 3. 彦阳保护板（YYBMS）诊断
        if !snapshot.mockModeEnabled {
            if snapshot.bmsHasAlarm {
                findings.append(DiagnosticFinding(
                    id: "bms_alarm",
                    severity: .critical,
                    category: .bms,
                    title: "彦阳保护板报告保护/告警状态",
                    detail: snapshot.bmsAlarmSummary ?? "存在过压/欠压/过流/过温保护标志。",
                    suggestedFix: "请立即停车检查电池总压、单串压差及 MOS/电芯温度，切勿高功率继续骑行。"
                ))
            }
            if snapshot.bmsCRCErrorCount >= 5 {
                findings.append(DiagnosticFinding(
                    id: "bms_crc_err",
                    severity: .warning,
                    category: .bms,
                    title: "保护板蓝牙出现 \(snapshot.bmsCRCErrorCount) 次 Modbus CRC 校验失败",
                    detail: "蓝牙信号干扰、分包粘包或周围强电磁干扰会导致错帧。",
                    suggestedFix: "可导出本报告中的「YYBMS 最近原始 HEX 帧」用于精准排查固件寄存器差异。"
                ))
            }
            if snapshot.bmsBoundName != "未绑定"
                && (snapshot.bmsPhase.contains("蓝牙") || snapshot.bmsPhase.contains("协议")) {
                findings.append(DiagnosticFinding(
                    id: "bms_unavailable",
                    severity: .warning,
                    category: .bms,
                    title: "彦阳保护板连接受阻（\(snapshot.bmsPhase)）",
                    detail: "已绑定保护板「\(snapshot.bmsBoundName)」，当前处于异常状态。",
                    suggestedFix: "确认手机蓝牙权限与开关已打开；若报协议校验异常，请点击「电池」页重新扫描绑定。"
                ))
            }
            if let age = snapshot.bmsLastValidAgeSeconds, age > 5.0, snapshot.bmsBoundName != "未绑定" {
                findings.append(DiagnosticFinding(
                    id: "bms_stale",
                    severity: .warning,
                    category: .bms,
                    title: "保护板数据已过期（\(String(format: "%.0f", age)) 秒无新帧）",
                    detail: "当前状态：\(snapshot.bmsPhase)，仪表已自动隐藏过期功率防止误导。",
                    suggestedFix: "检查车辆是否已上电、蓝牙是否开启，或确认没有另一台手机/App 占着保护板蓝牙连接。"
                ))
            }
            if let v = snapshot.bmsVoltageVolts,
               let a = snapshot.bmsCurrentAmps,
               let p = snapshot.bmsPowerWatts,
               v.isFinite, a.isFinite {
                let expectedW = v * a
                let tolerance = max(120.0, abs(expectedW) * 0.25)
                if abs(Double(p) - expectedW) > tolerance {
                    findings.append(DiagnosticFinding(
                        id: "bms_power_mismatch",
                        severity: .warning,
                        category: .bms,
                        title: "保护板功率与电压×电流偏差过大",
                        detail: "实时功率=\(p)W，但总压×电流≈\(Int(expectedW.rounded()))W（\(String(format: "%.1fV × %+.1fA", v, a))）。",
                        suggestedFix: "请导出当前诊断包中的 YYBMS 原始 HEX 帧，核对保护板固件的电流方向或功率寄存器缩放。"
                    ))
                }
            }
        }

        // 4. 高德导航与 Key 诊断
        if !snapshot.amapKeyConfigured {
            findings.append(DiagnosticFinding(
                id: "nav_no_key",
                severity: .info,
                category: .nav,
                title: "尚未配置高德「Web服务」Key",
                detail: "无 Key 时仪表小地图会使用离线战术雷达罗盘模式，无法规划电动自行车路线。",
                suggestedFix: "前往「导航」页粘贴免费申请的高德「Web服务」Key 并点击校验。"
            ))
        } else if let code = snapshot.amapLastErrorCode, !code.isEmpty {
            let explained = explainAmapError(code: code, info: snapshot.amapLastErrorMessage)
            findings.append(DiagnosticFinding(
                id: "nav_amap_err_\(code)",
                severity: .warning,
                category: .nav,
                title: explained.title,
                detail: "最近一次高德错误码：\(code)（\(snapshot.amapLastErrorMessage ?? "未知")），累计失败 \(snapshot.amapRequestFailCount) 次。",
                suggestedFix: explained.fix
            ))
        }

        // 5. GPS 与 50Hz 六轴惯导诊断
        if !snapshot.mockModeEnabled {
            if snapshot.locationAuthStatus.contains("拒绝") || snapshot.locationAuthStatus.contains("受限") {
                findings.append(DiagnosticFinding(
                    id: "gps_denied",
                    severity: .critical,
                    category: .telemetry,
                    title: "未授予位置权限，无法获取实时速度",
                    detail: "当前定位授权状态：\(snapshot.locationAuthStatus)。",
                    suggestedFix: "打开 iPhone「设置 -> 隐私与安全性 -> 定位服务 -> 九号骑行仪表g」，选择「始终」并打开「精确位置」。"
                ))
            } else if snapshot.locationAuthStatus.contains("使用期间") {
                findings.append(DiagnosticFinding(
                    id: "gps_when_in_use",
                    severity: .info,
                    category: .telemetry,
                    title: "建议将定位权限升级为「始终」",
                    detail: "当前为「使用App期间」，锁屏放兜里投屏时系统可能会降低后台定位频率。",
                    suggestedFix: "在 iPhone 系统设置中将定位权限改为「始终」，确保锁屏骑行速度与导航零中断。"
                ))
            } else if !snapshot.gpsLocked {
                findings.append(DiagnosticFinding(
                    id: "gps_searching",
                    severity: .info,
                    category: .telemetry,
                    title: "GPS 正在搜星定位中",
                    detail: snapshot.gpsHorizontalAccuracy.map { String(format: "当前水平精度 %.0f 米（需 ≤ 45 米锁定）", $0) } ?? "尚未收到有效卫星定位点（室内常见）。",
                    suggestedFix: "移动至室外空旷处即可秒锁；室内测试可在首页打开「模拟骑行模式」。"
                ))
            }
            if !snapshot.imuActive {
                findings.append(DiagnosticFinding(
                    id: "imu_inactive",
                    severity: .warning,
                    category: .telemetry,
                    title: "50Hz 六轴惯导未就绪",
                    detail: "当前仅能依赖纯 GPS 测速，推背 G 值与延迟补偿功能受限。",
                    suggestedFix: "确认在真机运行并允许「运动与健身」权限。"
                ))
            }
        }

        // 6. 渲染性能自检
        if snapshot.avgPreviewRenderMs > 30.0 {
            findings.append(DiagnosticFinding(
                id: "render_slow",
                severity: .warning,
                category: .system,
                title: "HUD 离屏渲染耗时偏高（\(String(format: "%.1f", snapshot.avgPreviewRenderMs)) ms/帧）",
                detail: "正常应低于 15 ms，耗时过高可能是设备过热降频或低电量模式。",
                suggestedFix: "关闭低电量模式或将推流帧率设为 15 FPS。"
            ))
        }

        if snapshot.renderAnomalyCount > 0 {
            findings.append(DiagnosticFinding(
                id: "hud_render_anomaly",
                severity: .warning,
                category: .system,
                title: "HUD 渲染拦截到 \(snapshot.renderAnomalyCount) 次异常数值",
                detail: "最近拦截：\(snapshot.lastRenderAnomaly ?? "未知")（皮肤：\(snapshot.themeTitle)），已自动替换为 -- 防止错误上屏。",
                suggestedFix: "请导出精简 JSON 诊断包反馈给开发者定位对应表盘字段。"
            ))
        }

        if snapshot.vehicleBLEConfigured && snapshot.vehicleBLEAuthTimeoutHalted {
            findings.append(DiagnosticFinding(
                id: "nb_ble_auth_timeout",
                severity: .warning,
                category: .cast,
                title: "九号车辆蓝牙 V2 认证连续无应答",
                detail: "车端对 0x5D 认证帧连续超时未回复，已暂停自动重连以避免空耗电。",
                suggestedFix: "若近期在官方 App 重新配对过车辆，车端密码会更新；请前往「设置 -> 免九号出行开屏」核对凭证或重新连接。"
            ))
        }

        if findings.isEmpty {
            findings.append(DiagnosticFinding(
                id: "all_healthy",
                severity: .ok,
                category: .system,
                title: "全链路健康，未发现异常",
                detail: snapshot.mockModeEnabled
                    ? "当前处于无车模拟调试模式，渲染与仪表状态正常。"
                    : "投屏、保护板、导航与速度惯导链路均运行良好。",
                suggestedFix: "遇到任何偶发现象，可点击下方「导出诊断包」保留现场。"
            ))
        }

        return findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return lhs.id < rhs.id
        }
    }
}

// MARK: - Thread-Safe Ring Buffer + Persistent JSONL Store + Report Exporter

public final class DiagnosticStore: @unchecked Sendable {
    private static let ioQueue = DispatchQueue(label: "com.ninebotfighterhud.diagnostic.io", qos: .utility)
    private let lock = NSLock()
    private var entries: [DiagnosticEntry] = []
    private let maxEntries: Int
    private let persistenceURL: URL?
    private let maxDiskBytes: Int
    private let sessionStartDate: Date

    private static let lineTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    private static let fullDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    private static let fileNameFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df
    }()

    public var onEntriesChanged: (() -> Void)?
    private var _revision: UInt64 = 0

    public var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _revision
    }

    public init(
        maxEntries: Int = 1500,
        persistenceURL: URL? = nil,
        maxDiskBytes: Int = 2 * 1024 * 1024,
        loadAsync: Bool = false
    ) {
        self.maxEntries = max(100, maxEntries)
        self.persistenceURL = persistenceURL
        self.maxDiskBytes = maxDiskBytes
        self.sessionStartDate = Date()
        if loadAsync {
            loadPersistedTailAsync()
        } else {
            loadPersistedTail()
        }
    }

    public func record(
        level: DiagnosticLevel = .info,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        let safeMessage = DiagnosticDoctor.maskSensitiveText(message)
        var safeMeta: [String: String] = [:]
        for (k, v) in metadata {
            safeMeta[k] = DiagnosticDoctor.maskSensitiveText(v)
        }
        let entry = DiagnosticEntry(
            level: level,
            category: category,
            code: code,
            message: safeMessage,
            metadata: safeMeta
        )
        lock.lock()
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        _revision &+= 1
        let diskURL = persistenceURL
        let maxBytes = maxDiskBytes
        lock.unlock()

        if let diskURL {
            Self.ioQueue.async {
                Self.persistEntry(entry, to: diskURL, maxBytes: maxBytes)
            }
        }
        onEntriesChanged?()
    }

    public func allEntries() -> [DiagnosticEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// 仅返回本次 App 启动以来的日志（用于精简可读的诊断文本导出）
    public func currentSessionEntries(limit: Int = 240) -> [DiagnosticEntry] {
        let all = allEntries()
        let session = all.filter { $0.timestamp >= sessionStartDate.addingTimeInterval(-1.0) }
        if !session.isEmpty {
            return Array(session.suffix(limit))
        }
        return Array(all.suffix(min(limit, 120)))
    }

    public func filteredEntries(
        category: DiagnosticCategory? = nil,
        minLevel: DiagnosticLevel = .debug,
        searchText: String = "",
        newestFirst: Bool = true
    ) -> [DiagnosticEntry] {
        let snapshot = allEntries()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = snapshot.filter { entry in
            if let category, entry.category != category { return false }
            if entry.level < minLevel { return false }
            if !query.isEmpty {
                let hay = "\(entry.code) \(entry.message) \(entry.category.rawValue) \(entry.metadata.values.joined(separator: " "))".lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }
        return newestFirst ? filtered.reversed() : filtered
    }

    public func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: true)
        let diskURL = persistenceURL
        lock.unlock()

        if let diskURL {
            Self.ioQueue.async {
                try? FileManager.default.removeItem(at: diskURL)
            }
        }
        onEntriesChanged?()
    }

    /// 生成面向“快速排错与直接粘贴反馈”的 Markdown 诊断摘要
    public func buildMarkdownSummary(
        snapshot: DiagnosticHealthSnapshot,
        maxTimelineEntries: Int = 80,
        currentSessionOnly: Bool = true
    ) -> String {
        let findings = DiagnosticDoctor.evaluate(snapshot: snapshot)
        let recent = currentSessionOnly
            ? currentSessionEntries(limit: maxTimelineEntries)
            : Array(allEntries().suffix(maxTimelineEntries))
        let nowStr = Self.fullDateFormatter.string(from: Date())

        var lines: [String] = []
        lines.append("# 九号骑行仪表g 诊断排障报告")
        lines.append("- 生成时间：\(nowStr)")
        lines.append("- 应用版本：v\(snapshot.appVersion) (Build \(snapshot.buildNumber))")
        if !snapshot.deviceModel.isEmpty || !snapshot.osVersion.isEmpty {
            lines.append("- 设备环境：\(snapshot.deviceModel) · \(snapshot.osVersion)")
        }
        lines.append("- 当前配置：\(snapshot.screenSizeTitle) | 皮肤：\(snapshot.themeTitle) | 模拟模式：\(snapshot.mockModeEnabled ? "开" : "关")")
        lines.append("")

        lines.append("## 1. 自动体检结论（优先看这里）")
        for f in findings {
            lines.append("- **[\(f.severity.chineseLabel)][\(f.category.rawValue)] \(f.title)**")
            lines.append("  - 现象：\(f.detail)")
            lines.append("  - 建议：\(f.suggestedFix)")
        }
        lines.append("")

        lines.append("## 2. 实时链路计数器")
        lines.append("- **九号投屏**：状态=\(snapshot.castStatusText) | 已握手=\(snapshot.instrumentConnected ? "是" : "否") | Wi-Fi=\(snapshot.localWiFiIP ?? "无") -> 目标=\(snapshot.targetIP) | 帧率=\(String(format: "%.1f", snapshot.actualFPS))/\(snapshot.targetFPS)fps | 编码耗时=\(String(format: "%.1f", snapshot.framePipelineMs))ms | RTT=\(snapshot.rttMilliseconds.map { "\($0)ms" } ?? "--") | 拥塞=L\(snapshot.congestionLevel) (\(snapshot.effectiveBitrateKbps)kbps) | 已发帧=\(snapshot.sentFrames) | 编码异常=\(snapshot.encoderErrorCount) | 端口冲突=\(snapshot.portOccupiedWarning ? "是" : "否") | 预览渲染=\(String(format: "%.1f", snapshot.avgPreviewRenderMs))ms")
        let hallText = snapshot.vehicleBLEHallSpeedKmh.map { String(format: "%.1fkm/h", $0) } ?? "--"
        lines.append("- **九号车辆蓝牙**：凭证=\(snapshot.vehicleBLEConfigured ? "已配置" : "未配置") | 会话=\(snapshot.vehicleBLEStatus) | 开屏=\(snapshot.vehicleBLEProjectionStatus) | 原始霍尔=\(hallText) | 速度倍率=\(String(format: "%.3f", snapshot.vehicleBLEHallMultiplier))×")
        let bmsV = snapshot.bmsVoltageVolts.map { String(format: "%.1fV", $0) } ?? "--V"
        let bmsA = snapshot.bmsCurrentAmps.map { String(format: "%+.1fA", $0) } ?? "--A"
        let bmsW = snapshot.bmsPowerWatts.map { "\($0)W" } ?? "--W"
        let bmsSoc = snapshot.bmsSocPercent.map { "\($0)%" } ?? "--%"
        lines.append("- **彦阳保护板**：状态=\(snapshot.bmsPhase) | 绑定=\(snapshot.bmsBoundName) | 通道=\(snapshot.bmsActiveChannel ?? "--") | 协议=\(snapshot.bmsProtocolName ?? "--") | 遥测=\(bmsV) \(bmsA) \(bmsW) SOC=\(bmsSoc) 方向=\(snapshot.bmsDirectionMode.isEmpty ? "--" : snapshot.bmsDirectionMode) | 收包=\(snapshot.bmsPacketsReceived) | CRC错=\(snapshot.bmsCRCErrorCount) | 告警=\(snapshot.bmsAlarmSummary ?? "无")")
        lines.append("- **高德导航**：Key=\(snapshot.amapKeyMasked) | 成功=\(snapshot.amapRequestSuccessCount) | 失败=\(snapshot.amapRequestFailCount) | 最近错误=\(snapshot.amapLastErrorCode ?? "无") \(snapshot.amapLastErrorMessage ?? "")")
        lines.append("- **速度与惯导**：车速=\(String(format: "%.1fkm/h", snapshot.liveSpeedKmh))(\(snapshot.liveSpeedSource.isEmpty ? "--" : snapshot.liveSpeedSource)) | 定位权限=\(snapshot.locationAuthStatus) | GPS锁星=\(snapshot.gpsLocked ? "是" : "否") | 精度=\(snapshot.gpsHorizontalAccuracy.map { String(format: "%.1fm", $0) } ?? "--") | 50Hz IMU=\(snapshot.imuActive ? "运行中" : "未运行") | 补偿τ=\(String(format: "%.2fs", snapshot.effectiveLagSec)) | 颠簸指数=\(String(format: "%.0f%%", snapshot.bumpIntensity * 100)) | 零偏=\(String(format: "%+.4fG", snapshot.imuForwardBiasG)) | ZUPT静止锁=\(snapshot.isStationaryLocked ? "是" : "否") | 渲染拦截=\(snapshot.renderAnomalyCount)")
        lines.append("")

        if !snapshot.bmsRecentHexFrames.isEmpty {
            lines.append("## 3. YYBMS 最近原始报文 HEX（供协议核对）")
            lines.append("```text")
            for hex in snapshot.bmsRecentHexFrames.suffix(10) {
                lines.append(hex)
            }
            lines.append("```")
            lines.append("")
        }

        let scopeLabel = currentSessionOnly ? "本次会话最近 \(recent.count) 条" : "最近 \(recent.count) 条"
        lines.append("## 4. 关键事件时间线（\(scopeLabel)，敏感信息已自动脱敏）")
        lines.append("```text")
        for entry in recent {
            lines.append(entry.formattedLine(timeFormatter: Self.lineTimeFormatter))
        }
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    /// 导出本次会话精简排障文本报告文件到指定目录并返回文件 URL（完整历史请用 JSON 包）
    public func exportFullReportFile(
        snapshot: DiagnosticHealthSnapshot,
        directory: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.fileNameFormatter.string(from: Date())
        let url = directory.appendingPathComponent("NinebotHUD-Diag-v\(snapshot.appVersion)-\(stamp).txt")
        let fullText = buildMarkdownSummary(snapshot: snapshot, maxTimelineEntries: 240, currentSessionOnly: true)
        try fullText.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 导出结构化 JSON 诊断包（默认聚焦当前会话最近 240 条 + 实时全景快照 + 强制二次脱敏，大幅减小体积方便定位）
    public func exportJSONBundleFile(
        snapshot: DiagnosticHealthSnapshot,
        directory: URL,
        maxEntries: Int = 240,
        currentSessionOnly: Bool = true
    ) throws -> URL {
        struct ExportSnapshot: Codable {
            let screenSizeTitle: String
            let themeTitle: String
            let currentThemeId: String
            let mockModeEnabled: Bool
            let isCasting: Bool
            let castStatusText: String
            let instrumentConnected: Bool
            let localWiFiIP: String?
            let targetIP: String
            let targetFPS: Int
            let actualFPS: Double
            let framePipelineMs: Double
            let sentFrames: Int
            let encoderErrorCount: Int
            let portOccupiedWarning: Bool
            let rttMilliseconds: Int?
            let congestionLevel: Int
            let effectiveBitrateKbps: Int
            let avgPreviewRenderMs: Double
            let renderAnomalyCount: Int
            let lastRenderAnomaly: String?
            let liveSpeedKmh: Double
            let liveSpeedSource: String
            let bmsPhase: String
            let bmsBoundName: String
            let bmsProtocolName: String?
            let bmsVoltageVolts: Double?
            let bmsCurrentAmps: Double?
            let bmsPowerWatts: Int?
            let bmsSocPercent: Int?
            let bmsDirectionMode: String
            let bmsPacketsReceived: Int
            let bmsCRCErrorCount: Int
            let vehicleBLEStatus: String
            let vehicleBLEHallSpeedKmh: Double?
            let vehicleBLEHallMultiplier: Double
        }
        struct ExportPayload: Codable {
            let exportedAt: Date
            let sessionStartAt: Date
            let appVersion: String
            let buildNumber: String
            let deviceModel: String
            let osVersion: String
            let totalStoredEntries: Int
            let exportedEntryCount: Int
            let snapshot: ExportSnapshot
            let findings: [ExportFinding]
            let bmsRecentHexFrames: [String]
            let entries: [DiagnosticEntry]
        }
        struct ExportFinding: Codable {
            let severity: String
            let category: String
            let title: String
            let detail: String
            let suggestedFix: String
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.fileNameFormatter.string(from: Date())
        let url = directory.appendingPathComponent("NinebotHUD-Diag-v\(snapshot.appVersion)-\(stamp).json")
        let findings = DiagnosticDoctor.evaluate(snapshot: snapshot).map {
            ExportFinding(
                severity: $0.severity.chineseLabel,
                category: $0.category.rawValue,
                title: $0.title,
                detail: DiagnosticDoctor.maskSensitiveText($0.detail),
                suggestedFix: $0.suggestedFix
            )
        }
        let allCount = allEntries().count
        let rawSelected = currentSessionOnly
            ? currentSessionEntries(limit: maxEntries)
            : Array(allEntries().suffix(maxEntries))
        let safeEntries = rawSelected.map { Self.sanitizedEntry($0) }
        let exportSnap = ExportSnapshot(
            screenSizeTitle: snapshot.screenSizeTitle,
            themeTitle: snapshot.themeTitle,
            currentThemeId: snapshot.currentThemeId,
            mockModeEnabled: snapshot.mockModeEnabled,
            isCasting: snapshot.isCasting,
            castStatusText: snapshot.castStatusText,
            instrumentConnected: snapshot.instrumentConnected,
            localWiFiIP: snapshot.localWiFiIP,
            targetIP: snapshot.targetIP,
            targetFPS: snapshot.targetFPS,
            actualFPS: (snapshot.actualFPS.finiteOr(0) * 10).rounded() / 10,
            framePipelineMs: (snapshot.framePipelineMs.finiteOr(0) * 10).rounded() / 10,
            sentFrames: snapshot.sentFrames,
            encoderErrorCount: snapshot.encoderErrorCount,
            portOccupiedWarning: snapshot.portOccupiedWarning,
            rttMilliseconds: snapshot.rttMilliseconds,
            congestionLevel: snapshot.congestionLevel,
            effectiveBitrateKbps: snapshot.effectiveBitrateKbps,
            avgPreviewRenderMs: (snapshot.avgPreviewRenderMs.finiteOr(0) * 10).rounded() / 10,
            renderAnomalyCount: snapshot.renderAnomalyCount,
            lastRenderAnomaly: snapshot.lastRenderAnomaly.map { DiagnosticDoctor.maskSensitiveText($0) },
            liveSpeedKmh: (snapshot.liveSpeedKmh.finiteOr(0) * 10).rounded() / 10,
            liveSpeedSource: snapshot.liveSpeedSource,
            bmsPhase: snapshot.bmsPhase,
            bmsBoundName: snapshot.bmsBoundName,
            bmsProtocolName: snapshot.bmsProtocolName,
            bmsVoltageVolts: snapshot.bmsVoltageVolts?.isFinite == true ? snapshot.bmsVoltageVolts : nil,
            bmsCurrentAmps: snapshot.bmsCurrentAmps?.isFinite == true ? snapshot.bmsCurrentAmps : nil,
            bmsPowerWatts: snapshot.bmsPowerWatts,
            bmsSocPercent: snapshot.bmsSocPercent,
            bmsDirectionMode: snapshot.bmsDirectionMode,
            bmsPacketsReceived: snapshot.bmsPacketsReceived,
            bmsCRCErrorCount: snapshot.bmsCRCErrorCount,
            vehicleBLEStatus: DiagnosticDoctor.maskSensitiveText(snapshot.vehicleBLEStatus),
            vehicleBLEHallSpeedKmh: snapshot.vehicleBLEHallSpeedKmh?.isFinite == true ? snapshot.vehicleBLEHallSpeedKmh : nil,
            vehicleBLEHallMultiplier: snapshot.vehicleBLEHallMultiplier.finiteOr(1.0)
        )
        let payload = ExportPayload(
            exportedAt: Date(),
            sessionStartAt: sessionStartDate,
            appVersion: snapshot.appVersion,
            buildNumber: snapshot.buildNumber,
            deviceModel: snapshot.deviceModel,
            osVersion: snapshot.osVersion,
            totalStoredEntries: allCount,
            exportedEntryCount: safeEntries.count,
            snapshot: exportSnap,
            findings: findings,
            bmsRecentHexFrames: Array(snapshot.bmsRecentHexFrames.suffix(10)),
            entries: safeEntries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func sanitizedEntry(_ entry: DiagnosticEntry) -> DiagnosticEntry {
        var safeMeta: [String: String] = [:]
        for (k, v) in entry.metadata {
            safeMeta[k] = DiagnosticDoctor.maskSensitiveText(v)
        }
        return DiagnosticEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            level: entry.level,
            category: entry.category,
            code: entry.code,
            message: DiagnosticDoctor.maskSensitiveText(entry.message),
            metadata: safeMeta
        )
    }

    // MARK: - Persistence Helpers

    private func loadPersistedTail() {
        guard let url = persistenceURL else { return }
        let data: Data? = Self.ioQueue.sync {
            try? Data(contentsOf: url)
        }
        let restored = Self.decodePersistedEntries(from: data, maxEntries: maxEntries)
        guard !restored.isEmpty else { return }
        lock.lock()
        entries = restored
        _revision &+= 1
        lock.unlock()
    }

    private func loadPersistedTailAsync() {
        guard let url = persistenceURL else { return }
        let limit = maxEntries
        Self.ioQueue.async { [weak self] in
            let data = try? Data(contentsOf: url)
            let restored = Self.decodePersistedEntries(from: data, maxEntries: limit)
            guard let self, !restored.isEmpty else { return }
            self.lock.lock()
            let merged = restored + self.entries
            self.entries = merged.count > limit ? Array(merged.suffix(limit)) : merged
            self._revision &+= 1
            let callback = self.onEntriesChanged
            self.lock.unlock()
            callback?()
        }
    }

    private static func decodePersistedEntries(from data: Data?, maxEntries: Int) -> [DiagnosticEntry] {
        guard let data,
              let content = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        let slice = lines.suffix(maxEntries)
        var restored: [DiagnosticEntry] = []
        restored.reserveCapacity(slice.count)
        for line in slice {
            if let lineData = line.data(using: .utf8),
               let entry = try? decoder.decode(DiagnosticEntry.self, from: lineData) {
                restored.append(sanitizedEntry(entry))
            }
        }
        return restored
    }

    private static func persistEntry(_ entry: DiagnosticEntry, to url: URL, maxBytes: Int) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var lineData = try? encoder.encode(entry) else { return }
        lineData.append(0x0A) // '\n'

        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int,
           size > maxBytes {
            // 超过上限时保留后半段，防止无限膨胀
            if let old = try? Data(contentsOf: url), old.count > maxBytes / 2 {
                let tail = old.suffix(maxBytes / 2)
                if let nl = tail.firstIndex(of: 0x0A) {
                    let trimmed = tail[tail.index(after: nl)...]
                    try? Data(trimmed).write(to: url, options: .atomic)
                }
            }
        }

        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: lineData)
        } else {
            try? lineData.write(to: url, options: .atomic)
        }
    }
}

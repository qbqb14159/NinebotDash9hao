import Foundation

/// 高德实况天气与下雨提醒状态快照（纯值类型，供全主题顶部下雨横幅无状态渲染）
public struct WeatherHUDState: Equatable, Sendable {
    public var liveWeather: String = ""
    public var temperatureC: Double? = nil
    public var todayForecast: String = ""
    public var rainAlertActive: Bool = false
    public var alertText: String = ""
    /// 提醒首次触发或文案变化时的单调时钟（秒），用于驱动 12 秒展示 / 10 分钟复提淡入淡出
    public var alertSinceUptime: TimeInterval = 0

    public init(
        liveWeather: String = "",
        temperatureC: Double? = nil,
        todayForecast: String = "",
        rainAlertActive: Bool = false,
        alertText: String = "",
        alertSinceUptime: TimeInterval = 0
    ) {
        self.liveWeather = liveWeather
        self.temperatureC = temperatureC
        self.todayForecast = todayForecast
        self.rainAlertActive = rainAlertActive
        self.alertText = alertText
        self.alertSinceUptime = alertSinceUptime
    }

    /// 模拟骑行下的下雨横幅预览样例
    public static func sampleRainPreview(since uptime: TimeInterval) -> WeatherHUDState {
        WeatherHUDState(
            liveWeather: "小雨",
            temperatureC: 19,
            todayForecast: "小雨转多云",
            rainAlertActive: true,
            alertText: "当前小雨 19°C · 路面湿滑注意减速",
            alertSinceUptime: uptime
        )
    }

    /// 计算当前时刻下雨横幅透明度（显示 12 秒、每 10 分钟复提一次，0.35s 淡入 / 0.6s 淡出）
    public func bannerAlpha(at nowUptime: TimeInterval) -> Double {
        guard rainAlertActive, alertSinceUptime > 0, !alertText.isEmpty else { return 0 }
        let age = nowUptime - alertSinceUptime
        guard age >= 0 else { return 0 }
        let showSec = 12.0
        let repeatSec = 600.0
        let cycle = age.truncatingRemainder(dividingBy: repeatSec)
        guard cycle < showSec else { return 0 }
        let fadeIn = min(1.0, max(0.0, cycle / 0.35))
        let fadeOut = min(1.0, max(0.0, (showSec - cycle) / 0.60))
        return min(fadeIn, fadeOut)
    }
}

/// 高德「Web服务」天气数据源（复用已配置高德 Key：逆地理拿 adcode + 每 15 分钟静默查实况/今日预报）
public final class AmapWeatherService: @unchecked Sendable {
    public static let refreshIntervalSeconds: TimeInterval = 900.0
    public static let failureRetrySeconds: TimeInterval = 120.0
    public static let regeoMoveThresholdMeters: Double = 3000.0

    public struct LiveWeather: Equatable, Sendable {
        public let weather: String
        public let temperatureC: Double?
    }

    public struct TodayForecast: Equatable, Sendable {
        public let date: String
        public let dayWeather: String
        public let nightWeather: String
    }

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 6.0
            cfg.timeoutIntervalForResource = 10.0
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
    }

    /// 判定天气文本是否含两轮车湿滑风险（雨 / 雪 / 冰雹）
    public static func isWetWeather(_ text: String) -> Bool {
        text.contains("雨") || text.contains("雪") || text.contains("冰雹")
    }

    public static func parseRegeoAdcode(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? String) == "1",
              let regeo = root["regeocode"] as? [String: Any],
              let comp = regeo["addressComponent"] as? [String: Any],
              let adcode = comp["adcode"] as? String,
              adcode.count == 6,
              adcode.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return adcode
    }

    public static func parseLiveWeather(_ data: Data) -> LiveWeather? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? String) == "1",
              let lives = root["lives"] as? [[String: Any]],
              let first = lives.first,
              let weather = first["weather"] as? String, !weather.isEmpty else {
            return nil
        }
        var temp: Double?
        if let raw = first["temperature"] as? String, let t = Double(raw), t.isFinite, t > -80, t < 70 {
            temp = t
        }
        return LiveWeather(weather: weather, temperatureC: temp)
    }

    public static func parseTodayForecast(_ data: Data) -> TodayForecast? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? String) == "1",
              let forecasts = root["forecasts"] as? [[String: Any]],
              let first = forecasts.first,
              let casts = first["casts"] as? [[String: Any]],
              let today = casts.first else {
            return nil
        }
        let date = today["date"] as? String ?? ""
        let dayW = today["dayweather"] as? String ?? ""
        let nightW = today["nightweather"] as? String ?? ""
        guard !dayW.isEmpty || !nightW.isEmpty else { return nil }
        return TodayForecast(date: date, dayWeather: dayW, nightWeather: nightW)
    }

    /// 结合实况与今日预报合成下雨提醒横幅状态
    public static func buildHUDState(
        live: LiveWeather?,
        forecast: TodayForecast?,
        previous: WeatherHUDState,
        nowUptime: TimeInterval
    ) -> WeatherHUDState {
        let liveText = live?.weather ?? ""
        let tempText = live?.temperatureC.map { String(format: " %.0f°C", $0) } ?? ""
        let fcSummary: String = {
            guard let forecast else { return "" }
            if forecast.dayWeather == forecast.nightWeather { return forecast.dayWeather }
            return "\(forecast.dayWeather)转\(forecast.nightWeather)"
        }()

        var alertActive = false
        var alertText = ""
        if isWetWeather(liveText) {
            alertActive = true
            alertText = "当前\(liveText)\(tempText) · 路面湿滑注意减速"
        } else if let forecast, isWetWeather(forecast.dayWeather) || isWetWeather(forecast.nightWeather) {
            alertActive = true
            let wetDesc = isWetWeather(forecast.dayWeather) ? forecast.dayWeather : forecast.nightWeather
            alertText = "今日预报有\(wetDesc)\(tempText) · 建议提前备雨具"
        }

        let since: TimeInterval
        if !alertActive {
            since = 0
        } else if previous.rainAlertActive && previous.alertText == alertText && previous.alertSinceUptime > 0 {
            since = previous.alertSinceUptime
        } else {
            since = nowUptime
        }

        return WeatherHUDState(
            liveWeather: liveText,
            temperatureC: live?.temperatureC,
            todayForecast: fcSummary,
            rainAlertActive: alertActive,
            alertText: alertText,
            alertSinceUptime: since
        )
    }

    public func fetchAdcode(gcj02: GeoCoordinate, apiKey: String) async -> String? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        var comps = URLComponents(string: "https://restapi.amap.com/v3/geocode/regeo")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "location", value: String(format: "%.6f,%.6f", gcj02.longitude, gcj02.latitude)),
            URLQueryItem(name: "extensions", value: "base")
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "GET"
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        return Self.parseRegeoAdcode(data)
    }

    public func fetchWeather(adcode: String, apiKey: String) async -> (live: LiveWeather?, forecast: TodayForecast?) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, adcode.count == 6 else { return (nil, nil) }

        let currentSession = session
        @Sendable func query(extensions: String) async -> Data? {
            var comps = URLComponents(string: "https://restapi.amap.com/v3/weather/weatherInfo")
            comps?.queryItems = [
                URLQueryItem(name: "key", value: key),
                URLQueryItem(name: "city", value: adcode),
                URLQueryItem(name: "extensions", value: extensions)
            ]
            guard let url = comps?.url else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.httpMethod = "GET"
            guard let (data, resp) = try? await currentSession.data(for: req),
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return data
        }

        async let baseData = query(extensions: "base")
        async let allData = query(extensions: "all")
        let live = (await baseData).flatMap(Self.parseLiveWeather)
        let forecast = (await allData).flatMap(Self.parseTodayForecast)
        return (live, forecast)
    }
}

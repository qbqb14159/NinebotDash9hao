import Foundation

/// GitHub Release 版本更新信息模型
public struct AppReleaseUpdateInfo: Equatable, Sendable {
    public let latestVersion: String
    public let tagName: String
    public let releaseTitle: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let publishedAt: String?

    public init(
        latestVersion: String,
        tagName: String,
        releaseTitle: String,
        releaseNotes: String,
        htmlURL: URL,
        publishedAt: String? = nil
    ) {
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.releaseTitle = releaseTitle
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
    }
}

/// 轻量只读 GitHub Releases 版本更新检查器（离线/无网热点时静默跳过，绝不自动下载安装）
public enum AppUpdateChecker {
    public static let defaultRepoOwner = "qbqb14159"
    public static let defaultRepoName = "NinebotFighterHUD"

    public static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(defaultRepoOwner)/\(defaultRepoName)/releases/latest")!
    }

    public static var releasesPageURL: URL {
        URL(string: "https://github.com/\(defaultRepoOwner)/\(defaultRepoName)/releases")!
    }

    /// 语义化版本号解析（支持 `v0.9.0`、`0.10.1` 等格式）
    public static func parseVersionComponents(_ raw: String) -> [Int] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s = String(s.dropFirst())
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// 判断 `candidate` 是否严格高于 `current`（例如 `v0.10.0` > `0.9.0`）
    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let a = parseVersionComponents(candidate)
        let b = parseVersionComponents(current)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    private struct GitHubReleasePayload: Decodable {
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
    }

    /// 解析 GitHub `/releases/latest` 响应 JSON；仅当线上版本严格高于 `currentVersion` 时返回更新信息
    public static func parseLatestReleaseJSON(
        _ data: Data,
        currentVersion: String
    ) throws -> AppReleaseUpdateInfo? {
        let decoded = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        if decoded.draft == true || decoded.prerelease == true {
            return nil
        }
        guard let url = URL(string: decoded.html_url) else { return nil }
        let normalizedLatest = decoded.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "v", with: "", options: [.anchored, .caseInsensitive])
        guard isNewerVersion(normalizedLatest, than: currentVersion) else {
            return nil
        }
        return AppReleaseUpdateInfo(
            latestVersion: normalizedLatest,
            tagName: decoded.tag_name,
            releaseTitle: decoded.name?.isEmpty == false ? decoded.name! : decoded.tag_name,
            releaseNotes: decoded.body ?? "",
            htmlURL: url,
            publishedAt: decoded.published_at
        )
    }

    /// 异步查询最新 Release（5 秒超时，无网/限流时抛出或由调用方静默忽略）
    public static func fetchUpdateIfAvailable(
        currentVersion: String,
        url: URL = latestReleaseAPIURL,
        session: URLSession = .shared
    ) async throws -> AppReleaseUpdateInfo? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.0)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NinebotFighterHUD/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        return try parseLatestReleaseJSON(data, currentVersion: currentVersion)
    }
}

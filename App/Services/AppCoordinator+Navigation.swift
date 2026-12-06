import CoreGraphics
import Foundation
import NavHUDCore

@MainActor
extension AppCoordinator {
    // MARK: - Amap Web Service Navigation

    func saveAndVerifyAmapKey() {
        let trimmed = amapKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainStore.saveAmapKey(trimmed)
            cachedAmapKey = trimmed
        } catch {
            amapKeyStatus = error.localizedDescription
            return
        }
        guard !trimmed.isEmpty else {
            amapKeyStatus = "已清除高德 Key"
            return
        }
        isVerifyingKey = true
        amapKeyStatus = "正在验证高德 Web 服务 Key…"
        Task {
            do {
                let message = try await amapService.verifyKey(trimmed)
                self.amapKeyStatus = message
                self.recordAmapSuccess(code: "AMAP_KEY_OK", message: "高德 Web 服务 Key 校验通过")
            } catch {
                self.amapKeyStatus = error.localizedDescription
                self.recordAmapFailure(error, action: "Key 校验")
            }
            self.isVerifyingKey = false
        }
    }

    func performPOISearch() {
        let key = cachedAmapKey
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        isSearchingPOI = true
        let nearGCJ02 = telemetryManager.currentSnapshot().lastCoordinateWGS84.map(CoordinateTransform.wgs84ToGCJ02)
        activeSearchTask?.cancel()
        activeSearchTask = Task {
            do {
                let tips = try await amapService.searchInputTips(keywords: query, nearGCJ02: nearGCJ02, apiKey: key)
                guard !Task.isCancelled else { return }
                self.searchResults = tips
                self.navStatusBanner = tips.isEmpty ? "未找到匹配地点" : nil
                self.recordAmapSuccess(code: "AMAP_POI_OK", message: "目的地联想命中 \(tips.count) 条结果")
            } catch {
                guard !Task.isCancelled else { return }
                self.navStatusBanner = error.localizedDescription
                self.recordAmapFailure(error, action: "目的地搜索")
            }
            self.isSearchingPOI = false
        }
    }

    func previewNavigationRoutes(to destination: POITip) {
        let recent = RecentDestination(
            name: destination.name,
            address: destination.address.isEmpty ? destination.district : destination.address,
            location: destination.location
        )
        previewNavigationRoutes(to: recent)
    }

    func previewNavigationRoutes(to recent: RecentDestination) {
        let key = cachedAmapKey
        guard !key.isEmpty else {
            navStatusBanner = "请先配置并保存高德「Web服务」Key"
            return
        }
        guard let live = telemetryManager.currentSnapshot().lastCoordinateWGS84 ?? (settings.mockModeEnabled ? GeoCoordinate(latitude: 39.9985, longitude: 116.4720) : nil) else {
            navStatusBanner = "正在等待手机 GPS 定位锁定，请移至室外或开启模拟模式"
            return
        }
        let originGCJ02 = CoordinateTransform.wgs84ToGCJ02(live)
        let mode = settings.cyclingRouteMode
        pendingDestination = recent
        candidateRoutes = []
        selectedCandidateRouteIndex = 0
        isLoadingCandidateRoutes = true
        navStatusBanner = "正在规划\(mode.title)路线（最多 3 条方案）…"
        navSessionID &+= 1
        let sessionToken = navSessionID

        Task {
            do {
                let routes = try await amapService.planRouteOptions(
                    from: originGCJ02,
                    to: recent.location,
                    destinationName: recent.name,
                    mode: mode,
                    apiKey: key,
                    maxAlternatives: 3
                )
                guard self.navSessionID == sessionToken else { return }
                self.isLoadingCandidateRoutes = false
                self.candidateRoutes = routes
                self.selectedCandidateRouteIndex = 0
                self.navStatusBanner = routes.count > 1
                    ? "已规划 \(routes.count) 条\(mode.title)备选方案，请选择后出发"
                    : "已规划\(mode.title)路线，确认后即可出发"
            } catch {
                guard self.navSessionID == sessionToken else { return }
                self.isLoadingCandidateRoutes = false
                self.candidateRoutes = []
                self.navStatusBanner = error.localizedDescription
                self.recordAmapFailure(error, action: "备选路线规划")
            }
        }
    }

    func refreshCandidateRoutesForCurrentMode() {
        guard let target = pendingDestination else { return }
        previewNavigationRoutes(to: target)
    }

    func selectCandidateRoute(index: Int) {
        guard candidateRoutes.indices.contains(index) else { return }
        selectedCandidateRouteIndex = index
    }

    func clearNavigationCandidates() {
        navSessionID &+= 1
        pendingDestination = nil
        candidateRoutes = []
        selectedCandidateRouteIndex = 0
        isLoadingCandidateRoutes = false
        if !isNavigating {
            navStatusBanner = nil
        }
    }

    @discardableResult
    func confirmCandidateRouteSelection() -> Bool {
        guard !candidateRoutes.isEmpty else { return false }
        let idx = max(0, min(candidateRoutes.count - 1, selectedCandidateRouteIndex))
        let chosen = candidateRoutes[idx]
        if let dest = pendingDestination {
            recordRecentDestination(dest)
        }
        let live = telemetryManager.currentSnapshot().lastCoordinateWGS84
            ?? (settings.mockModeEnabled ? GeoCoordinate(latitude: 39.9985, longitude: 116.4720) : nil)
        pendingDestination = nil
        candidateRoutes = []
        selectedCandidateRouteIndex = 0
        isLoadingCandidateRoutes = false

        navEngine.startNavigation(route: chosen)
        isNavigating = true
        activeRouteDestinationName = chosen.destinationName
        navStatusBanner = "导航中：前往 \(chosen.destinationName)（\(String(format: "%.1f", chosen.totalDistanceMeters / 1000)) km）"
        recordAmapSuccess(
            code: "AMAP_ROUTE_OK",
            message: "已开航（方案 \(idx + 1)）：\(chosen.destinationName) · \(chosen.mode.title)（\(String(format: "%.1f", chosen.totalDistanceMeters / 1000)) km）"
        )
        if let live {
            maybeRefreshDarkMapSnapshot(wgs84: live, uptime: ProcessInfo.processInfo.systemUptime, force: true)
        }
        scheduleImmediateFrameRender()
        return true
    }

    func startNavigation(to destination: POITip) {
        let recent = RecentDestination(name: destination.name, address: destination.address.isEmpty ? destination.district : destination.address, location: destination.location)
        recordRecentDestination(recent)
        startNavigation(to: destination.location, name: destination.name)
    }

    func startNavigation(to recent: RecentDestination) {
        recordRecentDestination(recent)
        startNavigation(to: recent.location, name: recent.name)
    }

    func startNavigation(to destinationGCJ02: GeoCoordinate, name: String) {
        let key = cachedAmapKey
        guard !key.isEmpty else {
            navStatusBanner = "请先配置并保存高德「Web服务」Key"
            return
        }
        guard let live = telemetryManager.currentSnapshot().lastCoordinateWGS84 ?? (settings.mockModeEnabled ? GeoCoordinate(latitude: 39.9985, longitude: 116.4720) : nil) else {
            navStatusBanner = "正在等待手机 GPS 定位锁定，请移至室外或开启模拟模式"
            return
        }
        let originGCJ02 = CoordinateTransform.wgs84ToGCJ02(live)
        navStatusBanner = "正在规划\(settings.cyclingRouteMode.title)路线…"
        let mode = settings.cyclingRouteMode
        navSessionID &+= 1
        let sessionToken = navSessionID

        Task {
            do {
                let route = try await amapService.planRoute(
                    from: originGCJ02,
                    to: destinationGCJ02,
                    destinationName: name,
                    mode: mode,
                    apiKey: key
                )
                guard self.navSessionID == sessionToken else { return }
                self.navEngine.startNavigation(route: route)
                self.isNavigating = true
                self.activeRouteDestinationName = route.destinationName
                self.navStatusBanner = "导航中：前往 \(name)（\(String(format: "%.1f", route.totalDistanceMeters / 1000)) km）"
                self.recordAmapSuccess(code: "AMAP_ROUTE_OK", message: "已开航：\(name) · \(mode.title)（\(String(format: "%.1f", route.totalDistanceMeters / 1000)) km）")
                self.maybeRefreshDarkMapSnapshot(wgs84: live, uptime: ProcessInfo.processInfo.systemUptime, force: true)
                self.scheduleImmediateFrameRender()
            } catch {
                guard self.navSessionID == sessionToken else { return }
                self.navStatusBanner = error.localizedDescription
                self.recordAmapFailure(error, action: "路线规划")
            }
        }
    }

    func stopNavigation() {
        navSessionID &+= 1
        isRerouting = false
        pendingDestination = nil
        candidateRoutes = []
        selectedCandidateRouteIndex = 0
        isLoadingCandidateRoutes = false
        navEngine.stopNavigation()
        isNavigating = false
        activeRouteDestinationName = nil
        navStatusBanner = "已结束导航，切回自由巡航战术雷达"
        appendLog("已停止导航")
        if settings.themeStyle == .pureMap,
           let coord = telemetryManager.currentSnapshot().lastCoordinateWGS84 {
            maybeRefreshDarkMapSnapshot(wgs84: coord, uptime: ProcessInfo.processInfo.systemUptime, force: true)
        }
        scheduleImmediateFrameRender()
    }

    func triggerAutoReroute(_ trigger: NavigationEngine.RerouteTrigger) {
        guard !isRerouting else { return }
        let key = cachedAmapKey
        guard !key.isEmpty else { return }
        isRerouting = true
        let sessionToken = navSessionID
        navStatusBanner = "检测到偏航，正在自动重算路线…"
        appendLog("触发偏航自动重算")

        Task {
            defer { self.isRerouting = false }
            do {
                let route = try await amapService.planRoute(
                    from: trigger.originGCJ02,
                    to: trigger.destinationGCJ02,
                    destinationName: trigger.destinationName,
                    mode: trigger.mode,
                    apiKey: key
                )
                guard self.navSessionID == sessionToken, self.isNavigating else { return }
                self.navEngine.startNavigation(route: route)
                self.navStatusBanner = "偏航重算完成：继续前往 \(trigger.destinationName)"
                self.recordAmapSuccess(code: "AMAP_REROUTE_OK", message: "偏航自动重算完成")
            } catch {
                guard self.navSessionID == sessionToken, self.isNavigating else { return }
                self.navStatusBanner = "偏航重算暂不可用，保持雷达引导"
                self.recordAmapFailure(error, action: "偏航重算")
            }
        }
    }

    func maybeRefreshDarkMapSnapshot(wgs84: GeoCoordinate, uptime: TimeInterval, force: Bool = false) {
        let isPureMap = settings.themeStyle == .pureMap
        let wantsStreetMap = isPureMap || (settings.navDisplayMode == .darkStreetMap && settings.navWindowMode != .off && isNavigating)
        guard wantsStreetMap,
              (!isFetchingMap || force) else { return }
        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        let existing = navEngine.hudState
        let distFromMapCenter: Double
        if let mapCenter = existing.mapCenterGCJ02, existing.mapSnapshotImage != nil {
            distFromMapCenter = CoordinateTransform.distanceMeters(from: mapCenter, to: gcj)
        } else {
            distFromMapCenter = .greatestFiniteMagnitude
        }
        let prefetchThreshold = existing.mapSafePanRadiusMeters > 0
            ? max(28.0, existing.mapSafePanRadiusMeters * 0.72)
            : 35.0
        let needPrefetch = existing.mapSnapshotImage == nil || distFromMapCenter >= prefetchThreshold
        guard force || (needPrefetch && uptime - lastMapFetchAt >= 1.2) else { return }

        isFetchingMap = true
        lastMapFetchAt = uptime
        lastMapFetchLocation = gcj
        let useLightMap = settings.hudAppearanceMode == .light || settings.themeStyle.prefersLightMap
        let sessionToken = navSessionID
        let startedWhileNavigating = isNavigating
        mapFetchEpoch &+= 1
        let epoch = mapFetchEpoch

        Task {
            defer {
                if self.mapFetchEpoch == epoch {
                    self.isFetchingMap = false
                }
            }
            // iOS 优先使用系统 MapKit（国内底层高德数据，原生深浅色抗锯齿 1400×1400 高清底图），
            // 失败时自动无缝回退到高德 HTTP 街景瓦片
            let snap: MapTileSnapshot?
            if let appleSnap = await appleMapService.fetchModernStreetSnapshot(centerWGS84: wgs84, lightMode: useLightMap) {
                snap = appleSnap
            } else {
                snap = await amapService.fetchDarkStreetSnapshot(centerGCJ02: gcj, zoom: 17, lightMode: useLightMap)
            }

            guard self.mapFetchEpoch == epoch else { return }
            if startedWhileNavigating && self.navSessionID != sessionToken { return }
            let stillWants = self.settings.themeStyle == .pureMap || self.isNavigating
            guard stillWants else { return }

            if let snap {
                self.navEngine.updateMapSnapshot(
                    snap.image,
                    centerGCJ02: snap.centerGCJ02,
                    metersPerPixel: snap.metersPerPixel,
                    safePanRadiusMeters: snap.safePanRadiusMeters,
                    isWeakNetwork: false
                )
                self.scheduleImmediateFrameRender()
            } else {
                let cur = self.navEngine.hudState
                let stillCovered: Bool
                if cur.mapSnapshotImage != nil,
                   let mapCenter = cur.mapCenterGCJ02,
                   cur.mapSafePanRadiusMeters > 0 {
                    stillCovered = CoordinateTransform.distanceMeters(from: mapCenter, to: gcj) <= cur.mapSafePanRadiusMeters
                } else {
                    stillCovered = false
                }
                self.navEngine.updateMapSnapshot(
                    cur.mapSnapshotImage,
                    centerGCJ02: cur.mapCenterGCJ02 ?? gcj,
                    metersPerPixel: cur.mapMetersPerPixel,
                    safePanRadiusMeters: cur.mapSafePanRadiusMeters,
                    isWeakNetwork: !stillCovered
                )
            }
        }
    }

    func maybeRefreshWeather(wgs84: GeoCoordinate, uptime: TimeInterval, force: Bool = false) {
        guard settings.weatherAlertEnabled, !isFetchingWeather else { return }
        let key = cachedAmapKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        let interval = lastWeatherFetchSucceeded
            ? AmapWeatherService.refreshIntervalSeconds
            : AmapWeatherService.failureRetrySeconds
        guard force || lastWeatherFetchAt <= 0 || (uptime - lastWeatherFetchAt) >= interval else { return }

        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs84)
        let needRegeo = cachedAdcode == nil
            || lastRegeoCoord.map { CoordinateTransform.distanceMeters(from: $0, to: gcj) >= AmapWeatherService.regeoMoveThresholdMeters } ?? true

        isFetchingWeather = true
        lastWeatherFetchAt = uptime
        let prevState = weatherState
        let existingAdcode = cachedAdcode

        Task { [weak self] in
            guard let self else { return }
            defer { self.isFetchingWeather = false }

            var adcode = existingAdcode
            if needRegeo {
                if let resolved = await self.weatherService.fetchAdcode(gcj02: gcj, apiKey: key) {
                    adcode = resolved
                    self.cachedAdcode = resolved
                    self.lastRegeoCoord = gcj
                }
            }
            guard let finalAdcode = adcode else {
                self.lastWeatherFetchSucceeded = false
                return
            }
            let (live, forecast) = await self.weatherService.fetchWeather(adcode: finalAdcode, apiKey: key)
            guard live != nil || forecast != nil else {
                self.lastWeatherFetchSucceeded = false
                return
            }
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let next = AmapWeatherService.buildHUDState(
                live: live,
                forecast: forecast,
                previous: prevState,
                nowUptime: nowUptime
            )
            self.weatherState = next
            self.lastWeatherFetchSucceeded = true
            if next.rainAlertActive && next.alertText != prevState.alertText {
                self.appendLog("高德天气提醒：\(next.alertText)")
            }
        }
    }

}

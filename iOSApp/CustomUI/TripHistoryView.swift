// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 功能 #6：骑行黑匣子行程列表页
struct TripHistoryView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @State private var tripPendingDelete: RecordedTrip?
    @State private var draftPendingDiscard: RecoverableTripDraft?
    @State private var liveDistanceKm: Double = 0
    @State private var livePointCount: Int = 0

    private var totalDistanceKm: Double {
        customStore.recordedTrips.reduce(0) { $0 + $1.summary.distanceKm }
    }

    private var totalDurationSec: TimeInterval {
        customStore.recordedTrips.reduce(0) { $0 + $1.summary.durationSec }
    }

    private var overallAvgWhPerKm: Double? {
        let validKm = customStore.recordedTrips.reduce(0.0) { $0 + $1.summary.distanceKm }
        let netWh = customStore.recordedTrips.reduce(0.0) { $0 + max(0.0, $1.summary.consumedWh - $1.summary.regenWh) }
        guard validKm >= 0.1, netWh > 0.01 else { return nil }
        return netWh / validKm
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                summaryOverviewCard

                if let errorText = customStore.tripPersistenceErrorBanner {
                    persistenceErrorBanner(errorText)
                }

                if !customStore.pendingFailedTrips.isEmpty {
                    pendingRetryListCard
                }

                if !customStore.recoverableTripDrafts.isEmpty {
                    recoverableDraftsCard
                }

                if liveDistanceKm >= TripRecorderStore.defaultMinimumDistanceKm {
                    activeSessionBanner
                }

                if customStore.recordedTrips.isEmpty {
                    emptyStateCard
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(customStore.recordedTrips) { trip in
                            NavigationLink {
                                TripDetailView(trip: trip, customStore: customStore)
                            } label: {
                                tripRowCard(trip)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    tripPendingDelete = trip
                                } label: {
                                    Label("删除行程", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("骑行记录")
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            customStore.reloadRecordedTrips()
            refreshLiveSessionStats()
        }
        .refreshable {
            customStore.reloadRecordedTrips()
            refreshLiveSessionStats()
        }
        .confirmationDialog(
            "删除这条骑行记录？",
            isPresented: Binding(
                get: { tripPendingDelete != nil },
                set: { if !$0 { tripPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = tripPendingDelete {
                Button("删除", role: .destructive) {
                    customStore.deleteRecordedTrip(id: target.id)
                    tripPendingDelete = nil
                }
            }
            Button("取消", role: .cancel) {
                tripPendingDelete = nil
            }
        } message: {
            Text("删除后将从本地文档目录移除该趟轨迹与统计文件，无法恢复。")
        }
        .confirmationDialog(
            "放弃这条未保存的骑行草稿？",
            isPresented: Binding(
                get: { draftPendingDiscard != nil },
                set: { if !$0 { draftPendingDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = draftPendingDiscard {
                Button("确认放弃", role: .destructive) {
                    customStore.discardDraft(sessionId: target.sessionId)
                    draftPendingDiscard = nil
                }
            }
            Button("取消", role: .cancel) {
                draftPendingDiscard = nil
            }
        } message: {
            Text("放弃后将永久删除该草稿记录且无法恢复；若草稿正被待重试行程依赖，系统将自动阻止单独删除。")
        }
    }

    private func refreshLiveSessionStats() {
        liveDistanceKm = CustomRideSessionHub.shared.currentSessionDistanceKm
        livePointCount = CustomRideSessionHub.shared.totalRecordedTrackPointCount
    }

    private func persistenceErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                customStore.dismissPersistenceError()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var pendingRetryListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "待重试保存的行程",
                systemImage: "arrow.triangle.2.circlepath.circle.fill",
                trailingText: "\(customStore.pendingFailedTrips.count) 趟",
                tint: .orange
            )
            ForEach(customStore.pendingFailedTrips) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(
                            format: "%@ · %.2f km · %@",
                            Self.formatDateHeader(item.trip.summary.startedAt),
                            item.trip.summary.distanceKm,
                            Self.formatDuration(item.trip.summary.durationSec)
                        ))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        Text("\(item.lastErrorMessage)（已尝试 \(item.retryCount) 次）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("立即重试") {
                        customStore.retryFailedTrip(sessionId: item.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var recoverableDraftsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "未保存骑行草稿（可恢复）",
                systemImage: "clock.arrow.circlepath",
                trailingText: "\(customStore.recoverableTripDrafts.count) 趟",
                tint: .blue
            )
            ForEach(customStore.recoverableTripDrafts) { draft in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.formatDateHeader(draft.startedAt))
                            .font(.caption.weight(.semibold).monospacedDigit())
                        Text(String(
                            format: "%.2f km · %@ · %d 个轨迹点",
                            draft.distanceKm,
                            Self.formatDuration(draft.durationSec),
                            draft.trackPointCount
                        ))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Button("放弃", role: .destructive) {
                            draftPendingDiscard = draft
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("恢复保存") {
                            customStore.recoverDraft(sessionId: draft.sessionId)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var summaryOverviewCard: some View {
        VStack(spacing: 12) {
            CustomCardHeader(
                title: "黑匣子累计统计",
                systemImage: "record.circle.fill",
                trailingText: "\(customStore.recordedTrips.count) 趟",
                tint: .blue
            )

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("累计里程")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f km", totalDistanceKm))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text("累计时长")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(Self.formatDuration(totalDurationSec))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text("平均能耗")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(overallAvgWhPerKm.map { String(format: "%.0f Wh/km", $0) } ?? "--")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var activeSessionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前行程记录中")
                    .font(.subheadline.weight(.semibold))
                Text(String(format: "已记录 %.2f km · %d 个轨迹点", liveDistanceKm, livePointCount))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("保存归档") {
                customStore.archiveCurrentRideNow(reason: "manual")
                refreshLiveSessionStats()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.green.opacity(0.30), lineWidth: 0.75)
        )
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "map.circle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("暂无骑行记录")
                .font(.headline)
            Text("开始投屏或持续车速超过 3 km/h 将自动开启记录；熄火/断连 5 秒或手动归档时自动保存（短于 100 米的挪车会自动过滤）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
        .customNativeCard()
    }

    private func tripRowCard(_ trip: RecordedTrip) -> some View {
        let s = trip.summary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.formatDateHeader(s.startedAt))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 6) {
                    if !trip.trackPoints.isEmpty {
                        Text("\(trip.trackPoints.count) 轨迹点")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                    Text(Self.reasonLabel(s.archiveReason))
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 0) {
                rowMetric(title: "里程", value: String(format: "%.2f km", s.distanceKm))
                rowMetric(title: "时长", value: Self.formatDuration(s.durationSec))
                rowMetric(title: "均速", value: String(format: "%.1f km/h", s.avgSpeedKmh))
                rowMetric(
                    title: "能耗",
                    value: s.avgWhPerKm.map { String(format: "%.0f Wh/km", $0) } ?? "--"
                )
            }
        }
        .padding(14)
        .customNativeCard(cornerRadius: 14)
    }

    private func rowMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func formatDateHeader(_ ts: TimeInterval) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: ts))
    }

    static func formatDuration(_ sec: TimeInterval) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%dh %02dm", h, m)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func reasonLabel(_ raw: String) -> String {
        switch raw {
        case PowerOffAutoStopReason.bleDisconnected.rawValue: return "断连归档"
        case PowerOffAutoStopReason.vehiclePoweredOff.rawValue: return "熄火归档"
        case "stop_streaming", "stop_stream": return "停流归档"
        case "reset_trip": return "清零前归档"
        case "crash_recovery": return "异常恢复"
        default: return "手动保存"
        }
    }
}
#endif

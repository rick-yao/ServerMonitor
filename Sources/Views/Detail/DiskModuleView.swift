import SwiftUI

/// Compact Disk capacity mount points list paired with real-time Disk I/O read/write trend chart.
struct DiskModuleView: View {
    let mounts: [DiskMountMetrics]
    let diskIO: DiskIOMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let defaultShowAllMounts: Bool
    let referenceDate: Date
    let isWideLayout: Bool

    @State private var showAllMounts: Bool

    init(
        mounts: [DiskMountMetrics],
        diskIO: DiskIOMetrics,
        history: [TimeSeriesPoint],
        timeRange: ChartTimeRange,
        defaultShowAllMounts: Bool,
        referenceDate: Date,
        isWideLayout: Bool = false
    ) {
        self.mounts = mounts
        self.diskIO = diskIO
        self.history = history
        self.timeRange = timeRange
        self.defaultShowAllMounts = defaultShowAllMounts
        self.referenceDate = referenceDate
        self.isWideLayout = isWideLayout
        _showAllMounts = State(initialValue: defaultShowAllMounts)
    }

    private var displayedMounts: [DiskMountMetrics] {
        if showAllMounts {
            return mounts
        }
        return mounts.filter { !$0.isSystemPseudo }
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 9) {
                DetailSectionHeader(title: "磁盘空间与实时 I/O", systemImage: "internaldrive") {
                    Toggle("系统挂载", isOn: $showAllMounts)
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .font(.caption2)
                        .pointingHandCursor()
                }

                // Inline real-time Read / Write speed pills
                HStack(spacing: 8) {
                    ioSpeedPill(label: "读 R", color: .blue, speed: formatSpeed(diskIO.readBytesPerSec, unit: .bytesPerSec))
                    ioSpeedPill(label: "写 W", color: .orange, speed: formatSpeed(diskIO.writeBytesPerSec, unit: .bytesPerSec))
                }

                diskIOChart

                mountsSection
            }
        }
        .onChange(of: defaultShowAllMounts) { _, newValue in
            showAllMounts = newValue
        }
    }

    // MARK: - Mount Points

    private var mountsSection: some View {
        let list = displayedMounts
        return VStack(alignment: .leading, spacing: 5) {
            Text("挂载点（\(list.count)）")
                .font(AppTypography.subsectionTitle)
                .foregroundStyle(.primary.opacity(0.8))
                .monospacedDigit()

            if list.isEmpty {
                Text("暂无可显示的磁盘挂载点")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                let idealListHeight = min(132, max(80, CGFloat(list.count) * 44))
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(list) { mount in
                            mountRow(mount)
                        }
                    }
                }
                .frame(minHeight: 80, idealHeight: idealListHeight, maxHeight: .infinity)
            }
        }
    }

    private func mountRow(_ mount: DiskMountMetrics) -> some View {
        let usageColor = mountUsageColor(mount.usedPercent)
        let ratio = min(1, max(0, mount.usedPercent / 100))

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 5) {
                Text(mount.mountPoint)
                    .font(AppTypography.rowPrimary)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(mount.filesystem)
                    .font(AppTypography.microBadge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                if mount.isSystemPseudo {
                    Text("系统")
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                Spacer(minLength: 4)

                Text("\(formatBytes(mount.usedBytes)) / \(formatBytes(mount.totalBytes))")
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: true, vertical: false)

                Text(formatPercent(mount.usedPercent))
                    .font(AppTypography.metricValueStrong)
                    .foregroundStyle(usageColor)
                    .monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                if ratio > 0.002 {
                    Capsule()
                        .fill(usageColor)
                        .scaleEffect(x: max(0.015, ratio), y: 1, anchor: .leading)
                }
            }
            .clipShape(Capsule())
            .frame(height: 5)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help("\(mount.mountPoint) (\(mount.device), \(mount.filesystem)) · 可用 \(formatBytes(mount.availableBytes))")
    }

    private func mountUsageColor(_ percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 80 { return .orange }
        return .green
    }

    // MARK: - Disk I/O Chart

    private var diskIOChart: some View {
        Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 98)
            } else {
                LightweightTimeSeriesChart(
                    history: history,
                    xDomain: xDomain,
                    fixedYMax: nil,
                    timeRange: timeRange,
                    yLabelWidth: 54,
                    yLabel: { formatSpeed($0, unit: .bytesPerSec) },
                    series: [
                        LightweightChartSeries(color: .blue, lineWidth: 1.75, fillTopOpacity: 0.20, value: \.diskReadBytesPerSec),
                        LightweightChartSeries(color: .orange, lineWidth: 1.75, value: \.diskWriteBytesPerSec)
                    ]
                ) { point in
                    HStack(spacing: 6) {
                        Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("读 \(formatSpeed(point.diskReadBytesPerSec, unit: .bytesPerSec))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                        Text("写 \(formatSpeed(point.diskWriteBytesPerSec, unit: .bytesPerSec))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                    )
                }
                .transaction { $0.animation = nil }
                .frame(height: 98)
            }
        }
    }

    private func ioSpeedPill(label: String, color: Color, speed: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(AppTypography.fieldLabel.weight(.semibold))
                .foregroundStyle(color)
            Spacer(minLength: 2)
            Text(speed)
                .font(AppTypography.kpiSpeed)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

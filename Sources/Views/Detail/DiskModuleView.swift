import Charts
import SwiftUI

/// Disk capacity mount points list (with color thresholds) paired with real-time Disk I/O read/write trend chart.
struct DiskModuleView: View {
    let mounts: [DiskMountMetrics]
    let diskIO: DiskIOMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let defaultShowAllMounts: Bool
    let referenceDate: Date
    let isWideLayout: Bool

    @State private var showAllMounts: Bool
    @State private var selectedDate: Date?

    init(
        mounts: [DiskMountMetrics],
        diskIO: DiskIOMetrics,
        history: [TimeSeriesPoint],
        timeRange: ChartTimeRange,
        defaultShowAllMounts: Bool,
        referenceDate: Date,
        isWideLayout: Bool = true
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

    private var hoveredPoint: TimeSeriesPoint? {
        DetailDashboardHelpers.nearestPoint(in: history, to: selectedDate)
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                DetailSectionHeader(title: "磁盘空间与实时 I/O", systemImage: "internaldrive") {
                    Toggle("显示系统挂载点", isOn: $showAllMounts)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption)
                }

                if isWideLayout {
                    HStack(alignment: .top, spacing: 18) {
                        mountsSection
                            .frame(maxWidth: .infinity, alignment: .top)

                        Divider()
                            .opacity(0.55)

                        diskIOSection
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        mountsSection

                        Divider()
                            .opacity(0.55)

                        diskIOSection
                    }
                }
            }
        }
        .onChange(of: defaultShowAllMounts) { _, newValue in
            showAllMounts = newValue
        }
    }

    // MARK: - Mount Points

    private var mountsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("文件系统挂载点（\(displayedMounts.count)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
            }

            if displayedMounts.isEmpty {
                Text("暂无可显示的磁盘挂载点")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                VStack(spacing: 9) {
                    ForEach(displayedMounts) { mount in
                        mountRow(mount)
                    }
                }
            }
        }
    }

    private func mountRow(_ mount: DiskMountMetrics) -> some View {
        let usageColor = mountUsageColor(mount.usedPercent)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(mount.mountPoint)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(mount.mountPoint) (\(mount.device))")

                Text(mount.filesystem)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                if mount.isSystemPseudo {
                    Text("系统")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                Spacer(minLength: 6)

                Text(formatPercent(mount.usedPercent))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(usageColor)
                    .monospacedDigit()
            }

            GeometryReader { geo in
                let ratio = min(1, max(0, mount.usedPercent / 100))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    if ratio > 0.002 {
                        Capsule()
                            .fill(usageColor)
                            .frame(width: max(4, geo.size.width * ratio))
                    }
                }
            }
            .frame(height: 7)

            HStack(spacing: 8) {
                Text(mount.device)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                Text("已用 \(formatBytes(mount.usedBytes)) / \(formatBytes(mount.totalBytes))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Text("可用 \(formatBytes(mount.availableBytes))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func mountUsageColor(_ percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 80 { return .orange }
        return .green
    }

    // MARK: - Disk I/O

    private var diskIOSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("实时块设备读写（\(timeRange.label)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    ioLegend(color: .blue, label: "读取")
                    ioLegend(color: .orange, label: "写入")
                }
            }

            HStack(spacing: 10) {
                ioSpeedBox(
                    title: "磁盘读取",
                    icon: "arrow.down.doc.fill",
                    color: .blue,
                    speed: formatSpeed(diskIO.readBytesPerSec, unit: .bytesPerSec)
                )
                ioSpeedBox(
                    title: "磁盘写入",
                    icon: "arrow.up.doc.fill",
                    color: .orange,
                    speed: formatSpeed(diskIO.writeBytesPerSec, unit: .bytesPerSec)
                )
            }

            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 160)
            } else {
                Chart {
                    ForEach(history) { point in
                        AreaMark(
                            x: .value("时间", point.timestamp),
                            y: .value("读取", point.diskReadBytesPerSec),
                            series: .value("系列", "读取面积")
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.blue.opacity(0.20), Color.blue.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("读取", point.diskReadBytesPerSec),
                            series: .value("系列", "读取")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("写入", point.diskWriteBytesPerSec),
                            series: .value("系列", "写入")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.orange)
                    }

                    if let point = hoveredPoint {
                        RuleMark(x: .value("选中时间", point.timestamp))
                            .foregroundStyle(.secondary.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .annotation(
                                position: .top,
                                spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                            ) {
                                HStack(spacing: 8) {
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
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                                )
                            }
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.25))
                        AxisValueLabel {
                            if let bytesPerSec = value.as(Double.self) {
                                Text(formatSpeed(bytesPerSec, unit: .bytesPerSec))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.secondary.opacity(0.14))
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(DetailDashboardHelpers.formatChartTime(date, range: timeRange))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXSelection(value: $selectedDate)
                .transaction { $0.animation = nil }
                .frame(height: 160)
            }
        }
    }

    private func ioSpeedBox(title: String, icon: String, color: Color, speed: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(speed)
                    .font(.headline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func ioLegend(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 10, height: 3)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

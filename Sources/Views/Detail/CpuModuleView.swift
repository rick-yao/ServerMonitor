import Charts
import SwiftUI

/// Compact CPU utilization headline, breakdown pills, load average, multi-series chart, and adaptive per-core grid.
struct CpuModuleView: View {
    let cpu: CpuMetrics
    let staticInfo: StaticSystemInfo?
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date
    var isCompactColumn: Bool = true

    @State private var selectedDate: Date?

    private var hoveredPoint: TimeSeriesPoint? {
        DetailDashboardHelpers.nearestPoint(in: history, to: selectedDate)
    }

    private var totalUsageColor: Color {
        if cpu.totalPercent >= 88 { return .red }
        if cpu.totalPercent >= 70 { return .orange }
        return .blue
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 9) {
                DetailSectionHeader(title: "CPU 与负载", systemImage: "cpu") {
                    Text("Load \(MetricFormatters.formatLoadAverage(cpu.load1, cpu.load5, cpu.load15))")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                        .help("Load Average (1m / 5m / 15m)")
                }

                // Headline total + compact breakdown strip
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(formatPercent(cpu.totalPercent))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(totalUsageColor)
                        .monospacedDigit()

                    if let info = staticInfo {
                        Text(info.coreSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        compactStat(color: .cyan, label: "用", value: formatPercent(cpu.userPercent))
                        compactStat(color: .orange, label: "系", value: formatPercent(cpu.systemPercent))
                        compactStat(color: .purple, label: "IO", value: formatPercent(cpu.iowaitPercent))
                    }
                }

                cpuTrendChart

                if !cpu.perCoreUsage.isEmpty {
                    perCoreSection
                }
            }
        }
    }

    private func compactStat(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
        }
    }

    private var cpuTrendChart: some View {
        let chartHeight: CGFloat = isCompactColumn ? 108 : 132

        return Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: chartHeight)
            } else {
                Chart {
                    ForEach(history) { point in
                        AreaMark(
                            x: .value("时间", point.timestamp),
                            y: .value("总计", point.cpuTotal),
                            series: .value("系列", "总计面积")
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.blue.opacity(0.22), Color.blue.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("总计", point.cpuTotal),
                            series: .value("系列", "总计")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("用户", point.cpuUser),
                            series: .value("系列", "用户")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.1))
                        .foregroundStyle(Color.cyan.opacity(0.85))

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("系统", point.cpuSystem),
                            series: .value("系列", "系统")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.1))
                        .foregroundStyle(Color.orange.opacity(0.85))

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("I/O", point.cpuIowait),
                            series: .value("系列", "I/O")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.1))
                        .foregroundStyle(Color.purple.opacity(0.85))
                    }

                    if let point = hoveredPoint {
                        RuleMark(x: .value("选中时间", point.timestamp))
                            .foregroundStyle(.secondary.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .annotation(
                                position: .top,
                                spacing: 3,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                            ) {
                                cpuHoverCard(for: point)
                            }
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.22))
                        AxisValueLabel {
                            if let pct = value.as(Double.self) {
                                Text("\(Int(pct))%")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.secondary.opacity(0.12))
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(DetailDashboardHelpers.formatChartTime(date, range: timeRange))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXSelection(value: $selectedDate)
                .transaction { $0.animation = nil }
                .frame(height: chartHeight)
            }
        }
    }

    private func cpuHoverCard(for point: TimeSeriesPoint) -> some View {
        HStack(spacing: 6) {
            Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("总 \(formatPercent(point.cpuTotal))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.blue)
                .monospacedDigit()
            Text("用 \(formatPercent(point.cpuUser))")
                .font(.caption2)
                .foregroundStyle(.cyan)
                .monospacedDigit()
            Text("系 \(formatPercent(point.cpuSystem))")
                .font(.caption2)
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

    // MARK: - Compact Per-Core Usage

    private var perCoreSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("分核负载（\(cpu.perCoreUsage.count) 核）")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text("空闲 \(formatPercent(cpu.idlePercent))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            if cpu.perCoreUsage.count <= 8 {
                compactCoreBarsGrid
            } else {
                heatmapCoreGrid
            }
        }
    }

    private var compactCoreBarsGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]

        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(cpu.perCoreUsage) { core in
                HStack(spacing: 5) {
                    Text("C\(core.id)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 22, alignment: .leading)

                    let ratio = min(1, max(0, core.usagePercent / 100))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(coreUsageColor(core.usagePercent))
                            .scaleEffect(x: max(0.02, ratio), y: 1, anchor: .leading)
                    }
                    .clipShape(Capsule())
                    .frame(height: 5)

                    Text(MetricFormatters.formatPercent(core.usagePercent, decimals: 0, clampTo100: true))
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .frame(width: 30, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .help("核心 \(core.id): \(formatPercent(core.usagePercent))")
            }
        }
    }

    private var heatmapCoreGrid: some View {
        let columns = [
            GridItem(.adaptive(minimum: 40, maximum: 54), spacing: 4)
        ]

        return ScrollView {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(cpu.perCoreUsage) { core in
                    let color = coreUsageColor(core.usagePercent)
                    let fillOpacity = heatmapOpacity(for: core.usagePercent)

                    VStack(spacing: 0.5) {
                        Text("C\(core.id)")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(MetricFormatters.formatPercent(core.usagePercent, decimals: 0, clampTo100: true))
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(color.opacity(fillOpacity), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(color.opacity(0.32), lineWidth: 0.6)
                    )
                    .help("核心 \(core.id): \(formatPercent(core.usagePercent))")
                }
            }
        }
        .frame(maxHeight: 84)
    }

    private func coreUsageColor(_ percent: Double) -> Color {
        if percent >= 85 { return .red }
        if percent >= 60 { return .orange }
        if percent >= 30 { return .blue }
        return .teal
    }

    private func heatmapOpacity(for percent: Double) -> Double {
        let clamped = min(100, max(0, percent))
        return 0.14 + (clamped / 100.0) * 0.42
    }
}

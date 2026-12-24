import Charts
import SwiftUI

/// CPU utilization headline, breakdown pills, load average, multi-series trend chart, and adaptive per-core display.
struct CpuModuleView: View {
    let cpu: CpuMetrics
    let staticInfo: StaticSystemInfo?
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date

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
            VStack(alignment: .leading, spacing: 14) {
                headerRow

                cpuTrendChart

                if !cpu.perCoreUsage.isEmpty {
                    Divider()
                        .opacity(0.55)
                    perCoreSection
                }
            }
        }
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader(title: "CPU 使用率与系统负载", systemImage: "cpu") {
                HStack(spacing: 6) {
                    Text("Load Average (1m / 5m / 15m)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(MetricFormatters.formatLoadAverage(cpu.load1, cpu.load5, cpu.load15))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    headlineTotal
                    Spacer(minLength: 8)
                    breakdownPills
                }

                VStack(alignment: .leading, spacing: 8) {
                    headlineTotal
                    breakdownPills
                }
            }
        }
    }

    private var headlineTotal: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(formatPercent(cpu.totalPercent))
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundStyle(totalUsageColor)
                .monospacedDigit()

            if let info = staticInfo {
                Text(info.coreSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var breakdownPills: some View {
        HStack(spacing: 8) {
            DetailLegendDot(color: .blue, label: "用户 user", value: formatPercent(cpu.userPercent))
            DetailLegendDot(color: .orange, label: "系统 sys", value: formatPercent(cpu.systemPercent))
            DetailLegendDot(color: .purple, label: "I/O 等待 iowait", value: formatPercent(cpu.iowaitPercent))
            DetailLegendDot(color: .secondary.opacity(0.6), label: "空闲 idle", value: formatPercent(cpu.idlePercent))
        }
    }

    private var cpuTrendChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("实时趋势（\(timeRange.label)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    inlineSeriesKey(color: .blue, label: "总计")
                    inlineSeriesKey(color: .cyan, label: "用户")
                    inlineSeriesKey(color: .orange, label: "系统")
                    inlineSeriesKey(color: .purple, label: "I/O 等待")
                }
            }

            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 175)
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
                                colors: [Color.blue.opacity(0.24), Color.blue.opacity(0.02)],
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
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("用户", point.cpuUser),
                            series: .value("系列", "用户")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.25))
                        .foregroundStyle(Color.cyan.opacity(0.9))

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("系统", point.cpuSystem),
                            series: .value("系列", "系统")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.25))
                        .foregroundStyle(Color.orange.opacity(0.9))

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("I/O 等待", point.cpuIowait),
                            series: .value("系列", "I/O 等待")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.25))
                        .foregroundStyle(Color.purple.opacity(0.9))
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
                                cpuHoverCard(for: point)
                            }
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.25))
                        AxisValueLabel {
                            if let pct = value.as(Double.self) {
                                Text("\(Int(pct))%")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { value in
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
                .frame(height: 175)
            }
        }
    }

    private func cpuHoverCard(for point: TimeSeriesPoint) -> some View {
        HStack(spacing: 8) {
            Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("总 \(formatPercent(point.cpuTotal))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.blue)
                .monospacedDigit()
            Text("用户 \(formatPercent(point.cpuUser))")
                .font(.caption2)
                .foregroundStyle(.cyan)
                .monospacedDigit()
            Text("系统 \(formatPercent(point.cpuSystem))")
                .font(.caption2)
                .foregroundStyle(.orange)
                .monospacedDigit()
            Text("I/O \(formatPercent(point.cpuIowait))")
                .font(.caption2)
                .foregroundStyle(.purple)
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

    private func inlineSeriesKey(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 10, height: 3)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Per-Core Usage

    private var perCoreSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("逻辑核心负载（\(cpu.perCoreUsage.count) 核）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                if cpu.perCoreUsage.count > 16 {
                    heatmapScaleLegend
                }
            }

            if cpu.perCoreUsage.count <= 16 {
                compactCoreBarsGrid
            } else {
                heatmapCoreGrid
            }
        }
    }

    private var compactCoreBarsGrid: some View {
        let columns = [
            GridItem(.adaptive(minimum: 148, maximum: 220), spacing: 10)
        ]

        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(cpu.perCoreUsage) { core in
                HStack(spacing: 8) {
                    Text("C\(core.id)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 28, alignment: .leading)

                    let ratio = min(1, max(0, core.usagePercent / 100))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(coreUsageColor(core.usagePercent))
                            .scaleEffect(x: max(0.02, ratio), y: 1, anchor: .leading)
                    }
                    .clipShape(Capsule())
                    .frame(height: 7)

                    Text(formatPercent(core.usagePercent))
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .help("核心 \(core.id): \(formatPercent(core.usagePercent))")
            }
        }
    }

    private var heatmapCoreGrid: some View {
        let columns = [
            GridItem(.adaptive(minimum: 44, maximum: 58), spacing: 5)
        ]

        return LazyVGrid(columns: columns, spacing: 5) {
            ForEach(cpu.perCoreUsage) { core in
                let color = coreUsageColor(core.usagePercent)
                let fillOpacity = heatmapOpacity(for: core.usagePercent)

                VStack(spacing: 1) {
                    Text("C\(core.id)")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(MetricFormatters.formatPercent(core.usagePercent, decimals: 0, clampTo100: true))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(color.opacity(fillOpacity), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(color.opacity(0.35), lineWidth: 0.75)
                )
                .help("核心 \(core.id): \(formatPercent(core.usagePercent))")
            }
        }
    }

    private var heatmapScaleLegend: some View {
        HStack(spacing: 6) {
            Text("低")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach([15.0, 40.0, 68.0, 92.0], id: \.self) { sample in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(coreUsageColor(sample).opacity(heatmapOpacity(for: sample)))
                        .frame(width: 12, height: 8)
                }
            }
            Text("高")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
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

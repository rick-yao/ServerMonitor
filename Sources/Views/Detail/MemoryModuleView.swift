import Charts
import SwiftUI

/// Memory & Swap utilization card with stacked breakdown bar and dual-series Swift Charts trend.
struct MemoryModuleView: View {
    let memory: MemoryMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date

    @State private var selectedDate: Date?

    private var hoveredPoint: TimeSeriesPoint? {
        DetailDashboardHelpers.nearestPoint(in: history, to: selectedDate)
    }

    private var usedAccentColor: Color {
        if memory.usedPercent >= 90 { return .red }
        if memory.usedPercent >= 80 { return .orange }
        return .blue
    }

    private var swapAccentColor: Color {
        if memory.swapUsedPercent >= 80 { return .red }
        return .orange
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    /// Computes normalized non-overlapping segment ratios summing to 1.0 for the stacked RAM bar.
    private var barSegments: (used: Double, cached: Double, buffers: Double, available: Double) {
        guard memory.totalBytes > 0 else {
            return (0, 0, 0, 1)
        }
        let total = Double(memory.totalBytes)
        let usedRatio = min(1, max(0, Double(memory.usedBytes) / total))
        let remainingAfterUsed = max(0, 1 - usedRatio)
        let cachedRatio = min(remainingAfterUsed, max(0, Double(memory.cachedBytes) / total))
        let remainingAfterCached = max(0, remainingAfterUsed - cachedRatio)
        let buffersRatio = min(remainingAfterCached, max(0, Double(memory.buffersBytes) / total))
        let availableRatio = max(0, remainingAfterCached - buffersRatio)
        return (usedRatio, cachedRatio, buffersRatio, availableRatio)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                DetailSectionHeader(title: "内存与 Swap", systemImage: "memorychip") {
                    Text("\(formatBytes(memory.usedBytes)) / \(formatBytes(memory.totalBytes))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                headlineSection

                stackedMemoryBar

                memoryLegendGrid

                Divider()
                    .opacity(0.55)

                swapSection

                Divider()
                    .opacity(0.55)

                memoryTrendChart
            }
        }
    }

    private var headlineSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(formatPercent(memory.usedPercent))
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(usedAccentColor)
                .monospacedDigit()

            Text("已用物理内存")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Text("可用 \(formatBytes(memory.availableBytes))")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var stackedMemoryBar: some View {
        let segments = barSegments
        return GeometryReader { geo in
            let width = geo.size.width
            HStack(spacing: 1.5) {
                if segments.used > 0.002 {
                    Rectangle()
                        .fill(usedAccentColor)
                        .frame(width: max(2, width * segments.used))
                }
                if segments.cached > 0.002 {
                    Rectangle()
                        .fill(Color.teal)
                        .frame(width: max(2, width * segments.cached))
                }
                if segments.buffers > 0.002 {
                    Rectangle()
                        .fill(Color.indigo)
                        .frame(width: max(2, width * segments.buffers))
                }
                Rectangle()
                    .fill(Color.primary.opacity(0.09))
                    .frame(maxWidth: .infinity)
            }
            .clipShape(Capsule())
        }
        .frame(height: 11)
    }

    private var memoryLegendGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8)
        ]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            memoryStatRow(color: usedAccentColor, title: "已用 Used", value: formatBytes(memory.usedBytes))
            memoryStatRow(color: .teal, title: "缓存 Cached", value: formatBytes(memory.cachedBytes))
            memoryStatRow(color: .indigo, title: "缓冲 Buffers", value: formatBytes(memory.buffersBytes))
            memoryStatRow(color: .secondary.opacity(0.45), title: "可用 Available", value: formatBytes(memory.availableBytes))
        }
    }

    private func memoryStatRow(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var swapSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Swap 交换空间")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if memory.hasSwap {
                    Text("\(formatBytes(memory.swapUsedBytes)) / \(formatBytes(memory.swapTotalBytes))（\(formatPercent(memory.swapUsedPercent))）")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                } else {
                    Text("未启用 Swap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
            }

            if memory.hasSwap {
                GeometryReader { geo in
                    let ratio = min(1, max(0, memory.swapUsedPercent / 100))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        if ratio > 0.002 {
                            Capsule()
                                .fill(swapAccentColor)
                                .frame(width: max(4, geo.size.width * ratio))
                        }
                    }
                }
                .frame(height: 7)
            }
        }
    }

    private var memoryTrendChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("内存与 Swap 趋势（\(timeRange.label)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    legendDash(color: .blue, label: "内存 %", dashed: false)
                    legendDash(color: .orange, label: "Swap %", dashed: true)
                }
            }

            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 155)
            } else {
                Chart {
                    ForEach(history) { point in
                        AreaMark(
                            x: .value("时间", point.timestamp),
                            y: .value("内存已用", point.memUsedPercent),
                            series: .value("系列", "内存面积")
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
                            y: .value("内存已用", point.memUsedPercent),
                            series: .value("系列", "内存")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("Swap 已用", point.swapUsedPercent),
                            series: .value("系列", "Swap")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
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
                                    Text("内存 \(formatPercent(point.memUsedPercent))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                        .monospacedDigit()
                                    Text("Swap \(formatPercent(point.swapUsedPercent))")
                                        .font(.caption2)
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
                .frame(height: 155)
            }
        }
    }

    private func legendDash(color: Color, label: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            if dashed {
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color)
                        .frame(width: 4, height: 2.5)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color)
                        .frame(width: 4, height: 2.5)
                }
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: 10, height: 3)
            }
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

import Charts
import SwiftUI

/// Compact Memory & Swap utilization card with stacked breakdown bar, inline Swap bar, and live trend chart.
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
            VStack(alignment: .leading, spacing: 9) {
                DetailSectionHeader(title: "内存与 Swap", systemImage: "memorychip") {
                    Text("\(formatBytes(memory.usedBytes)) / \(formatBytes(memory.totalBytes))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(formatPercent(memory.usedPercent))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(usedAccentColor)
                        .monospacedDigit()

                    Text("已用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Text("可用 \(formatBytes(memory.availableBytes))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                stackedMemoryBar

                // Compact 2x2 breakdown grid
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                    alignment: .leading,
                    spacing: 4
                ) {
                    memoryStatRow(color: usedAccentColor, title: "已用", value: formatBytes(memory.usedBytes))
                    memoryStatRow(color: .teal, title: "缓存", value: formatBytes(memory.cachedBytes))
                    memoryStatRow(color: .indigo, title: "缓冲", value: formatBytes(memory.buffersBytes))
                    memoryStatRow(color: .secondary.opacity(0.45), title: "可用", value: formatBytes(memory.availableBytes))
                }

                // Inline compact Swap bar
                HStack(spacing: 8) {
                    Text("Swap")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    if memory.hasSwap {
                        let swapRatio = min(1, max(0, memory.swapUsedPercent / 100))
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            if swapRatio > 0.002 {
                                Capsule()
                                    .fill(swapAccentColor)
                                    .scaleEffect(x: max(0.02, swapRatio), y: 1, anchor: .leading)
                            }
                        }
                        .clipShape(Capsule())
                        .frame(height: 5)

                        Text("\(formatBytes(memory.swapUsedBytes)) / \(formatBytes(memory.swapTotalBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Spacer()
                        Text("未启用")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                memoryTrendChart
            }
        }
    }

    private var stackedMemoryBar: some View {
        let segments = barSegments
        return GeometryReader { geo in
            let width = geo.size.width
            HStack(spacing: 1) {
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
        .frame(height: 8)
    }

    private func memoryStatRow(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var memoryTrendChart: some View {
        Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 108)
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
                                colors: [Color.blue.opacity(0.20), Color.blue.opacity(0.02)],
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
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("Swap 已用", point.swapUsedPercent),
                            series: .value("系列", "Swap")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                        .foregroundStyle(Color.orange)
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
                                HStack(spacing: 6) {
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
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                                )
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
                .frame(height: 108)
            }
        }
    }
}

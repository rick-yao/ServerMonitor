import SwiftUI

/// Compact Memory & Swap utilization card with stacked breakdown bar, inline Swap bar, and live trend chart.
struct MemoryModuleView: View {
    let memory: MemoryMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date

    private var usedAccentColor: Color {
        MetricPalette.usageColor(memory.usedPercent, warning: 80, critical: 90, normal: .blue)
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
                        .font(AppTypography.pillValue)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(formatPercent(memory.usedPercent))
                        .font(AppTypography.kpiHero)
                        .foregroundStyle(usedAccentColor)
                        .monospacedDigit()

                    Text("已用")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)

                    Spacer()

                    HStack(spacing: 4) {
                        Text("可用")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                        Text(formatBytes(memory.availableBytes))
                            .font(AppTypography.metricValueStrong)
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }
                }

                stackedMemoryBar

                // Compact 2x2 breakdown grid (plain HStack rows — zero LazyVGrid overhead)
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        memoryStatRow(color: usedAccentColor, title: "已用", value: formatBytes(memory.usedBytes))
                        memoryStatRow(color: .teal, title: "缓存", value: formatBytes(memory.cachedBytes))
                    }
                    HStack(spacing: 6) {
                        memoryStatRow(color: .indigo, title: "缓冲", value: formatBytes(memory.buffersBytes))
                        memoryStatRow(color: .secondary.opacity(0.45), title: "可用", value: formatBytes(memory.availableBytes))
                    }
                }

                // Inline compact Swap bar
                HStack(spacing: 8) {
                    Text("Swap")
                        .font(AppTypography.fieldLabel.weight(.medium))
                        .foregroundStyle(.secondary)

                    if memory.hasSwap {
                        CapsuleProgressBar(
                            ratio: memory.swapUsedPercent / 100.0,
                            tint: swapAccentColor,
                            height: 5.5
                        )

                        Text("\(formatBytes(memory.swapUsedBytes)) / \(formatBytes(memory.swapTotalBytes))")
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Spacer()
                        Text("未启用")
                            .font(AppTypography.fieldLabel)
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
        let usedColor = usedAccentColor
        return Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w > 1, h > 0 else { return }
            let bg = Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: h * 0.5)
            context.clip(to: bg)
            context.fill(bg, with: .color(Color.primary.opacity(0.09)))

            var x: CGFloat = 0
            let gap: CGFloat = 1
            let slices: [(Double, Color)] = [
                (segments.used, usedColor),
                (segments.cached, .teal),
                (segments.buffers, .indigo)
            ]
            for (ratio, color) in slices where ratio > 0.002 {
                let segW = max(2, w * CGFloat(ratio))
                context.fill(Path(CGRect(x: x, y: 0, width: segW, height: h)), with: .color(color))
                x += segW + gap
            }
        }
        .frame(height: 8)
        .allowsHitTesting(false)
    }

    private func memoryStatRow(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(AppTypography.fieldLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(value)
                .font(AppTypography.metricValueStrong)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var memoryTrendChart: some View {
        Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(minHeight: 108, idealHeight: 108, maxHeight: .infinity)
            } else {
                LightweightTimeSeriesChart(
                    history: history,
                    xDomain: xDomain,
                    fixedYMax: 100,
                    timeRange: timeRange,
                    yLabelWidth: 34,
                    yLabel: { "\(Int($0))%" },
                    series: [
                        LightweightChartSeries(color: .blue, lineWidth: 1.75, fillTopOpacity: 0.20, value: \.memUsedPercent),
                        LightweightChartSeries(color: .orange, lineWidth: 1.3, dash: [4, 3], value: \.swapUsedPercent)
                    ]
                ) { point in
                    HStack(spacing: 6) {
                        Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("内存 \(formatPercent(point.memUsedPercent))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                        Text("Swap \(formatPercent(point.swapUsedPercent))")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .monospacedDigit()
                    }
                }
                .transaction { $0.animation = nil }
                .frame(minHeight: 108, idealHeight: 108, maxHeight: .infinity)
            }
        }
    }
}

import SwiftUI

/// Compact CPU utilization headline, breakdown pills, load average, multi-series chart, and adaptive per-core grid.
struct CpuModuleView: View {
    let cpu: CpuMetrics
    let staticInfo: StaticSystemInfo?
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date
    var thermal: ThermalMetrics = .empty
    var isCompactColumn: Bool = true

    private var totalUsageColor: Color {
        MetricPalette.usageColor(cpu.totalPercent, warning: 70, critical: 88, normal: .blue)
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 9) {
                DetailSectionHeader(title: "CPU 与负载", systemImage: "cpu") {
                    Text("Load \(MetricFormatters.formatLoadAverage(cpu.load1, cpu.load5, cpu.load15))")
                        .font(AppTypography.pillValue)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                        .help("Load Average (1m / 5m / 15m)")
                }

                // Headline total + core summary, followed by dedicated breakdown strip (never cramped in 3-col)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(formatPercent(cpu.totalPercent))
                            .font(AppTypography.kpiHero)
                            .foregroundStyle(totalUsageColor)
                            .monospacedDigit()

                        Spacer(minLength: 4)

                        if let temp = thermal.cpuCelsius ?? thermal.primaryCelsius {
                            let tempColor = MetricPalette.temperatureColor(temp)
                            HStack(spacing: 3) {
                                Image(systemName: "thermometer.medium")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(formatTemperature(temp))
                                    .font(AppTypography.pillValue)
                                    .monospacedDigit()
                            }
                            .foregroundStyle(tempColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(tempColor.opacity(0.12), in: Capsule())
                            .help(thermalTooltip)
                        }

                        if let info = staticInfo {
                            Text(info.coreSummary)
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 10) {
                        compactStat(color: .cyan, label: "用户", value: formatPercent(cpu.userPercent))
                        compactStat(color: .orange, label: "系统", value: formatPercent(cpu.systemPercent))
                        compactStat(color: .purple, label: "IO", value: formatPercent(cpu.iowaitPercent))
                        Spacer(minLength: 0)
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
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(AppTypography.fieldLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppTypography.codeMeta)
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
    }

    private var cpuTrendChart: some View {
        let chartHeight: CGFloat = isCompactColumn ? 108 : 132

        return Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(minHeight: chartHeight, idealHeight: chartHeight, maxHeight: .infinity)
            } else {
                LightweightTimeSeriesChart(
                    history: history,
                    xDomain: xDomain,
                    fixedYMax: 100,
                    timeRange: timeRange,
                    yLabelWidth: 34,
                    yLabel: { "\(Int($0))%" },
                    series: [
                        LightweightChartSeries(color: .blue, lineWidth: 1.75, fillTopOpacity: 0.22, value: \.cpuTotal),
                        LightweightChartSeries(color: .cyan.opacity(0.85), lineWidth: 1.1, value: \.cpuUser),
                        LightweightChartSeries(color: .orange.opacity(0.85), lineWidth: 1.1, value: \.cpuSystem),
                        LightweightChartSeries(color: .purple.opacity(0.85), lineWidth: 1.1, value: \.cpuIowait)
                    ]
                ) { point in
                    cpuHoverCard(for: point)
                }
                .transaction { $0.animation = nil }
                .frame(minHeight: chartHeight, idealHeight: chartHeight, maxHeight: .infinity)
            }
        }
    }

    private func cpuHoverCard(for point: TimeSeriesPoint) -> some View {
        HStack(spacing: 6) {
            Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("总 \(formatPercent(point.cpuTotal))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
                .monospacedDigit()
            Text("用 \(formatPercent(point.cpuUser))")
                .font(.caption)
                .foregroundStyle(.cyan)
                .monospacedDigit()
            Text("系 \(formatPercent(point.cpuSystem))")
                .font(.caption)
                .foregroundStyle(.orange)
                .monospacedDigit()
            if let temp = point.cpuTempCelsius {
                Text(formatTemperature(temp))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MetricPalette.temperatureColor(temp))
                    .monospacedDigit()
            }
        }
    }

    private var thermalTooltip: String {
        if !thermal.sensors.isEmpty {
            return thermal.sensors
                .map { "\($0.name) \(formatTemperature($0.celsius, decimals: 1))" }
                .joined(separator: " · ")
        }
        if let temp = thermal.cpuCelsius ?? thermal.primaryCelsius {
            return "\(thermal.primaryLabel) 温度：\(formatTemperature(temp, decimals: 1))"
        }
        return "系统温度"
    }

    // MARK: - Compact Per-Core Usage

    private var perCoreSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("分核负载（\(cpu.perCoreUsage.count) 核）")
                    .font(AppTypography.subsectionTitle)
                    .foregroundStyle(.primary.opacity(0.8))
                    .monospacedDigit()
                Spacer()
                Text("空闲 \(formatPercent(cpu.idlePercent))")
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(.secondary)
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
        let cores = cpu.perCoreUsage
        let rowCount = (cores.count + 1) / 2
        return VStack(spacing: 4) {
            ForEach(0..<rowCount, id: \.self) { row in
                HStack(spacing: 6) {
                    coreBarCell(cores[row * 2])
                    if row * 2 + 1 < cores.count {
                        coreBarCell(cores[row * 2 + 1])
                    } else {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func coreBarCell(_ core: CoreUsage) -> some View {
        HStack(spacing: 5) {
            Text("C\(core.id)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 26, alignment: .leading)

            CapsuleProgressBar(
                ratio: core.usagePercent / 100.0,
                tint: coreUsageColor(core.usagePercent),
                height: 5.5
            )

            Text(MetricFormatters.formatPercent(core.usagePercent, decimals: 0, clampTo100: true))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .help("核心 \(core.id): \(formatPercent(core.usagePercent))")
    }

    private var heatmapCoreGrid: some View {
        let cores = cpu.perCoreUsage
        let columnCount = isCompactColumn ? 7 : 12
        let totalRows = max(1, (cores.count + columnCount - 1) / columnCount)
        // Exact integer row heights (34pt tile + 4pt spacing) with fixed-column VStack/HStack
        // (zero adaptive LazyVGrid recalculation, zero per-tile AppKit tooltip rects, zero Canvas text resolve!).
        let tileHeight: CGFloat = 34
        let rowSpacing: CGFloat = 4
        let visibleRows = min(3, totalRows)
        let scrollHeight = CGFloat(visibleRows) * tileHeight + CGFloat(visibleRows - 1) * rowSpacing

        let gridBody = VStack(spacing: rowSpacing) {
            ForEach(0..<totalRows, id: \.self) { row in
                let start = row * columnCount
                let end = min(cores.count, start + columnCount)
                HStack(spacing: 4) {
                    ForEach(start..<end, id: \.self) { idx in
                        heatmapCoreTile(cores[idx], tileHeight: tileHeight)
                    }
                    if end - start < columnCount {
                        ForEach(0..<(columnCount - (end - start)), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: tileHeight)
                        }
                    }
                }
            }
        }

        return Group {
            if totalRows <= 3 {
                gridBody
            } else {
                ScrollView {
                    gridBody
                }
                .frame(height: scrollHeight)
            }
        }
    }

    private func heatmapCoreTile(_ core: CoreUsage, tileHeight: CGFloat) -> some View {
        let color = coreUsageColor(core.usagePercent)
        let fillOpacity = heatmapOpacity(for: core.usagePercent)

        return VStack(spacing: 0.5) {
            Text("C\(core.id)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text(MetricFormatters.formatPercent(core.usagePercent, decimals: 0, clampTo100: true))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .frame(height: tileHeight)
        .background(color.opacity(fillOpacity), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(color.opacity(0.32), lineWidth: 0.6)
        )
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

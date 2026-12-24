import Charts
import SwiftUI

/// Network throughput headline, NIC selector, RX/TX trend chart, boot/session/vnstat summaries, and per-NIC table.
struct NetworkModuleView: View {
    let serverID: UUID
    let network: NetworkMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let speedUnit: SpeedUnit
    let defaultShowVirtual: Bool
    let referenceDate: Date

    @State private var showVirtualInterfaces: Bool
    @State private var selectedInterfaceName: String? = nil
    @State private var selectedDate: Date?

    init(
        serverID: UUID,
        network: NetworkMetrics,
        history: [TimeSeriesPoint],
        timeRange: ChartTimeRange,
        speedUnit: SpeedUnit,
        defaultShowVirtual: Bool,
        referenceDate: Date
    ) {
        self.serverID = serverID
        self.network = network
        self.history = history
        self.timeRange = timeRange
        self.speedUnit = speedUnit
        self.defaultShowVirtual = defaultShowVirtual
        self.referenceDate = referenceDate
        _showVirtualInterfaces = State(initialValue: defaultShowVirtual)
    }

    private var visibleInterfaces: [NetworkInterfaceMetrics] {
        network.filteredInterfaces(includeVirtual: showVirtualInterfaces)
    }

    private var activeInterface: NetworkInterfaceMetrics? {
        guard let name = selectedInterfaceName else { return nil }
        return visibleInterfaces.first(where: { $0.name == name })
    }

    private var currentRxSpeed: Double {
        if let iface = activeInterface {
            return iface.rxBytesPerSec
        }
        return network.totalRxBytesPerSec(includeVirtual: showVirtualInterfaces)
    }

    private var currentTxSpeed: Double {
        if let iface = activeInterface {
            return iface.txBytesPerSec
        }
        return network.totalTxBytesPerSec(includeVirtual: showVirtualInterfaces)
    }

    private var bootRxTotal: UInt64 {
        if let iface = activeInterface {
            return iface.bootRxBytes
        }
        return network.totalBootRxBytes(includeVirtual: showVirtualInterfaces)
    }

    private var bootTxTotal: UInt64 {
        if let iface = activeInterface {
            return iface.bootTxBytes
        }
        return network.totalBootTxBytes(includeVirtual: showVirtualInterfaces)
    }

    private var sessionRxTotal: UInt64 {
        if let iface = activeInterface {
            return iface.sessionRxBytes
        }
        return network.totalSessionRxBytes(includeVirtual: showVirtualInterfaces)
    }

    private var sessionTxTotal: UInt64 {
        if let iface = activeInterface {
            return iface.sessionTxBytes
        }
        return network.totalSessionTxBytes(includeVirtual: showVirtualInterfaces)
    }

    private var hoveredPoint: TimeSeriesPoint? {
        DetailDashboardHelpers.nearestPoint(in: history, to: selectedDate)
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    private var allInterfacesLabel: String {
        showVirtualInterfaces ? "全部网卡" : "全部物理网卡"
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                headerAndControls

                liveSpeedHeadline

                networkTrendChart

                trafficSummarySection

                if !visibleInterfaces.isEmpty {
                    Divider()
                        .opacity(0.55)
                    perInterfaceTable
                }
            }
        }
        .onChange(of: serverID) { _, _ in
            selectedInterfaceName = nil
            selectedDate = nil
        }
        .onChange(of: defaultShowVirtual) { _, newValue in
            showVirtualInterfaces = newValue
        }
        .onChange(of: showVirtualInterfaces) { _, _ in
            if let name = selectedInterfaceName,
               !visibleInterfaces.contains(where: { $0.name == name }) {
                selectedInterfaceName = nil
            }
        }
    }

    private var headerAndControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader(title: "网络吞吐与流量统计", systemImage: "network") {
                Toggle("显示虚拟网卡", isOn: $showVirtualInterfaces)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
            }

            HStack(spacing: 8) {
                Picker("网卡选择", selection: $selectedInterfaceName) {
                    Text(allInterfacesLabel).tag(String?.none)
                    ForEach(visibleInterfaces) { iface in
                        Text(iface.isVirtual ? "\(iface.name)（虚拟）" : iface.name)
                            .tag(Optional(iface.name))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 190, alignment: .leading)

                Spacer()

                Text("单位：\(speedUnit == .bytesPerSec ? "字节制" : "比特制")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var liveSpeedHeadline: some View {
        HStack(spacing: 12) {
            speedPill(
                title: "实时下载 (RX)",
                icon: "arrow.down.circle.fill",
                color: .blue,
                value: formatSpeed(currentRxSpeed, unit: speedUnit)
            )
            speedPill(
                title: "实时上传 (TX)",
                icon: "arrow.up.circle.fill",
                color: .green,
                value: formatSpeed(currentTxSpeed, unit: speedUnit)
            )
        }
    }

    private func speedPill(title: String, icon: String, color: Color, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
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

    private var networkTrendChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("收发速率趋势（\(timeRange.label)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if activeInterface != nil {
                    Text("· 趋势为整机汇总")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                HStack(spacing: 10) {
                    seriesTag(color: .blue, label: "下载 RX")
                    seriesTag(color: .green, label: "上传 TX")
                }
            }

            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 145)
            } else {
                Chart {
                    ForEach(history) { point in
                        AreaMark(
                            x: .value("时间", point.timestamp),
                            y: .value("下载", point.netRxBytesPerSec),
                            series: .value("系列", "下载面积")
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
                            y: .value("下载", point.netRxBytesPerSec),
                            series: .value("系列", "下载")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("上传", point.netTxBytesPerSec),
                            series: .value("系列", "上传")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.green)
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
                                    Text("↓ \(formatSpeed(point.netRxBytesPerSec, unit: speedUnit))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                        .monospacedDigit()
                                    Text("↑ \(formatSpeed(point.netTxBytesPerSec, unit: speedUnit))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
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
                                Text(formatSpeed(bytesPerSec, unit: speedUnit))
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
                .frame(height: 145)
            }
        }
    }

    private var trafficSummarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                trafficCard(
                    title: "开机累计流量",
                    rxText: formatBytes(bootRxTotal),
                    txText: formatBytes(bootTxTotal)
                )

                trafficCard(
                    title: "本次会话流量",
                    rxText: formatBytes(sessionRxTotal),
                    txText: formatBytes(sessionTxTotal)
                )
            }

            if let vnstat = network.vnstat {
                vnstatCard(vnstat)
            }
        }
    }

    private func trafficCard(title: String, rxText: String, txText: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Label {
                    Text(rxText)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.blue)
                }

                Spacer(minLength: 4)

                Label {
                    Text(txText)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.up")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func vnstatCard(_ vnstat: VnstatSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("vnstat 统计")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let iface = vnstat.interfaceName, !iface.isEmpty {
                    Text(iface)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("今日")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("↓ \(formatBytes(vnstat.todayRxBytes))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                        Text("↑ \(formatBytes(vnstat.todayTxBytes))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()
                    .frame(height: 26)

                VStack(alignment: .leading, spacing: 3) {
                    Text("本月")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("↓ \(formatBytes(vnstat.monthRxBytes))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                        Text("↑ \(formatBytes(vnstat.monthTxBytes))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 0.75)
        )
    }

    private var perInterfaceTable: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("网卡")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("实时下载")
                    .frame(width: 78, alignment: .trailing)
                Text("实时上传")
                    .frame(width: 78, alignment: .trailing)
                Text("开机累计")
                    .frame(width: 118, alignment: .trailing)
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.bottom, 2)

            ForEach(visibleInterfaces) { iface in
                let isSelected = selectedInterfaceName == iface.name
                Button {
                    selectedInterfaceName = isSelected ? nil : iface.name
                } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Text(iface.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            if iface.isVirtual {
                                Text("虚拟")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(formatSpeed(iface.rxBytesPerSec, unit: speedUnit))
                            .font(.caption)
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                            .frame(width: 78, alignment: .trailing)

                        Text(formatSpeed(iface.txBytesPerSec, unit: speedUnit))
                            .font(.caption)
                            .foregroundStyle(.green)
                            .monospacedDigit()
                            .frame(width: 78, alignment: .trailing)

                        Text("↓\(formatBytes(iface.bootRxBytes)) ↑\(formatBytes(iface.bootTxBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(width: 118, alignment: .trailing)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.025),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func seriesTag(color: Color, label: String) -> some View {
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

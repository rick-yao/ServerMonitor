import Charts
import SwiftUI

/// Compact Network throughput headline, NIC selector, RX/TX trend chart, traffic summaries, and scrollable NIC list.
struct NetworkModuleView: View {
    let serverID: UUID
    let network: NetworkMetrics
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let speedUnit: SpeedUnit
    let defaultShowVirtual: Bool
    let referenceDate: Date
    var isCompactColumn: Bool = true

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
        referenceDate: Date,
        isCompactColumn: Bool = true
    ) {
        self.serverID = serverID
        self.network = network
        self.history = history
        self.timeRange = timeRange
        self.speedUnit = speedUnit
        self.defaultShowVirtual = defaultShowVirtual
        self.referenceDate = referenceDate
        self.isCompactColumn = isCompactColumn
        _showVirtualInterfaces = State(initialValue: defaultShowVirtual)
    }

    private var visibleInterfaces: [NetworkInterfaceMetrics] {
        network.filteredInterfaces(includeVirtual: showVirtualInterfaces)
    }

    private var hoveredPoint: TimeSeriesPoint? {
        DetailDashboardHelpers.nearestPoint(in: history, to: selectedDate)
    }

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    private var allInterfacesLabel: String {
        showVirtualInterfaces ? "全部网卡" : "物理网卡"
    }

    var body: some View {
        let interfaces = visibleInterfaces
        let activeIface = selectedInterfaceName.flatMap { name in
            interfaces.first(where: { $0.name == name })
        }
        let rxSpeed = activeIface?.rxBytesPerSec ?? network.totalRxBytesPerSec(includeVirtual: showVirtualInterfaces)
        let txSpeed = activeIface?.txBytesPerSec ?? network.totalTxBytesPerSec(includeVirtual: showVirtualInterfaces)
        let bootRx = activeIface?.bootRxBytes ?? network.totalBootRxBytes(includeVirtual: showVirtualInterfaces)
        let bootTx = activeIface?.bootTxBytes ?? network.totalBootTxBytes(includeVirtual: showVirtualInterfaces)
        let sessionRx = activeIface?.sessionRxBytes ?? network.totalSessionRxBytes(includeVirtual: showVirtualInterfaces)
        let sessionTx = activeIface?.sessionTxBytes ?? network.totalSessionTxBytes(includeVirtual: showVirtualInterfaces)

        DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                // Single-row header with inline NIC picker + virtual toggle
                DetailSectionHeader(title: "网络与流量", systemImage: "network") {
                    HStack(spacing: 6) {
                        Picker("网卡", selection: $selectedInterfaceName) {
                            Text(allInterfacesLabel).tag(String?.none)
                            ForEach(interfaces) { iface in
                                Text(iface.isVirtual ? "\(iface.name) (虚)" : iface.name)
                                    .tag(Optional(iface.name))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.mini)
                        .frame(maxWidth: 112, alignment: .trailing)

                        Toggle("虚拟", isOn: $showVirtualInterfaces)
                            .toggleStyle(.checkbox)
                            .controlSize(.mini)
                            .font(.caption2)
                            .help("显示 lo / docker / veth 等虚拟网卡")
                    }
                }

                // Compact RX/TX speed headline
                HStack(spacing: 8) {
                    speedPill(
                        label: "↓ RX",
                        color: .blue,
                        value: formatSpeed(rxSpeed, unit: speedUnit)
                    )
                    speedPill(
                        label: "↑ TX",
                        color: .green,
                        value: formatSpeed(txSpeed, unit: speedUnit)
                    )
                }

                networkTrendChart

                // Compact Boot / Session / optional vnstat traffic row
                HStack(spacing: 6) {
                    trafficTile(title: "开机累计", rxText: formatBytes(bootRx), txText: formatBytes(bootTx))
                    trafficTile(title: "本次会话", rxText: formatBytes(sessionRx), txText: formatBytes(sessionTx))
                }

                if let vnstat = network.vnstat {
                    vnstatStrip(vnstat)
                }

                if !interfaces.isEmpty {
                    perInterfaceTable(interfaces: interfaces)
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

    private func speedPill(label: String, color: Color, value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
            Spacer(minLength: 2)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var networkTrendChart: some View {
        Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(height: 108)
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
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Color.blue)

                        LineMark(
                            x: .value("时间", point.timestamp),
                            y: .value("上传", point.netTxBytesPerSec),
                            series: .value("系列", "上传")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Color.green)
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
                                    Text("↓ \(formatSpeed(point.netRxBytesPerSec, unit: speedUnit))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                        .monospacedDigit()
                                    Text("↑ \(formatSpeed(point.netTxBytesPerSec, unit: speedUnit))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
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
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.22))
                        AxisValueLabel {
                            if let bytesPerSec = value.as(Double.self) {
                                Text(formatSpeed(bytesPerSec, unit: speedUnit))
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

    private func trafficTile(title: String, rxText: String, txText: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("↓\(rxText)")
                    .foregroundStyle(.blue)
                Spacer(minLength: 2)
                Text("↑\(txText)")
                    .foregroundStyle(.green)
            }
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func vnstatStrip(_ vnstat: VnstatSummary) -> some View {
        HStack(spacing: 8) {
            Text("vnstat")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("今日 ↓\(formatBytes(vnstat.todayRxBytes)) ↑\(formatBytes(vnstat.todayTxBytes))")
                .font(.caption2)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 2)
            Text("本月 ↓\(formatBytes(vnstat.monthRxBytes)) ↑\(formatBytes(vnstat.monthTxBytes))")
                .font(.caption2)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func perInterfaceTable(interfaces: [NetworkInterfaceMetrics]) -> some View {
        ScrollView {
            VStack(spacing: 2.5) {
                ForEach(interfaces) { iface in
                    let isSelected = selectedInterfaceName == iface.name
                    Button {
                        selectedInterfaceName = isSelected ? nil : iface.name
                    } label: {
                        HStack(spacing: 6) {
                            HStack(spacing: 4) {
                                Text(iface.name)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                if iface.isVirtual {
                                    Text("虚")
                                        .font(.system(size: 8.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 3)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text("↓\(formatSpeed(iface.rxBytesPerSec, unit: speedUnit))")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                                .monospacedDigit()
                                .lineLimit(1)

                            Text("↑\(formatSpeed(iface.txBytesPerSec, unit: speedUnit))")
                                .font(.caption2)
                                .foregroundStyle(.green)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.025),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(iface.name) · 开机累计 ↓\(formatBytes(iface.bootRxBytes)) ↑\(formatBytes(iface.bootTxBytes))")
                }
            }
        }
        .frame(maxHeight: 68)
    }
}

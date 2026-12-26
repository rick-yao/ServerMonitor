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
                        .pointingHandCursor()

                        Toggle("虚拟", isOn: $showVirtualInterfaces)
                            .toggleStyle(.checkbox)
                            .controlSize(.mini)
                            .font(.caption2)
                            .pointingHandCursor()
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
                .font(AppTypography.fieldLabel.weight(.semibold))
                .foregroundStyle(color)
            Spacer(minLength: 2)
            Text(value)
                .font(AppTypography.kpiSpeed)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var networkTrendChart: some View {
        Group {
            if history.count < 2 {
                DetailChartEmptyPlaceholder()
                    .frame(minHeight: 108, idealHeight: 108, maxHeight: .infinity)
            } else {
                LightweightTimeSeriesChart(
                    history: history,
                    xDomain: xDomain,
                    fixedYMax: nil,
                    timeRange: timeRange,
                    yLabelWidth: 54,
                    yLabel: { formatSpeed($0, unit: speedUnit) },
                    series: [
                        LightweightChartSeries(color: .blue, lineWidth: 1.75, fillTopOpacity: 0.20, value: \.netRxBytesPerSec),
                        LightweightChartSeries(color: .green, lineWidth: 1.75, value: \.netTxBytesPerSec)
                    ]
                ) { point in
                    HStack(spacing: 6) {
                        Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("↓ \(formatSpeed(point.netRxBytesPerSec, unit: speedUnit))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                        Text("↑ \(formatSpeed(point.netTxBytesPerSec, unit: speedUnit))")
                            .font(.caption.weight(.semibold))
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
                .transaction { $0.animation = nil }
                .frame(minHeight: 108, idealHeight: 108, maxHeight: .infinity)
            }
        }
    }

    private func trafficTile(title: String, rxText: String, txText: String) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            Text(title)
                .font(AppTypography.microBadge)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 4) {
                Text("↓")
                    .foregroundStyle(.blue)
                Text(rxText)
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .font(AppTypography.codeMeta)
            .monospacedDigit()
            HStack(spacing: 4) {
                Text("↑")
                    .foregroundStyle(.green)
                Text(txText)
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .font(AppTypography.codeMeta)
            .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func vnstatStrip(_ vnstat: VnstatSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("vnstat · 今日")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("↓\(formatBytes(vnstat.todayRxBytes))  ↑\(formatBytes(vnstat.todayTxBytes))")
                    .font(AppTypography.codeMeta)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            HStack(spacing: 6) {
                Text("vnstat · 本月")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("↓\(formatBytes(vnstat.monthRxBytes))  ↑\(formatBytes(vnstat.monthTxBytes))")
                    .font(AppTypography.codeMeta)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func perInterfaceTable(interfaces: [NetworkInterfaceMetrics]) -> some View {
        let tableHeight = min(68, max(26, CGFloat(interfaces.count) * 24))
        return ScrollView {
            VStack(spacing: 2.5) {
                ForEach(interfaces) { iface in
                    let isSelected = selectedInterfaceName == iface.name
                    Button {
                        selectedInterfaceName = isSelected ? nil : iface.name
                    } label: {
                        HStack(spacing: 6) {
                            HStack(spacing: 4) {
                                Text(iface.name)
                                    .font(AppTypography.rowPrimary)
                                    .lineLimit(1)
                                if iface.isVirtual {
                                    Text("虚")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 3.5)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text("↓\(formatSpeed(iface.rxBytesPerSec, unit: speedUnit))")
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(.blue)
                                .monospacedDigit()
                                .lineLimit(1)

                            Text("↑\(formatSpeed(iface.txBytesPerSec, unit: speedUnit))")
                                .font(AppTypography.codeMeta)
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
                    .pointingHandCursor()
                    .help("\(iface.name) · 开机累计 ↓\(formatBytes(iface.bootRxBytes)) ↑\(formatBytes(iface.bootTxBytes))")
                }
            }
        }
        .frame(height: tableHeight)
    }
}

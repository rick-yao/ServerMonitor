import SwiftUI

/// Top summary header displaying host metadata, SSH/IP endpoints, uptime, chart window picker, and reconnect control.
struct BasicInfoHeaderView: View {
    let runtime: ServerRuntimeState
    let store: MonitorStore

    private var staticInfo: StaticSystemInfo? {
        runtime.staticInfo
    }

    private var snapshot: MetricSnapshot? {
        runtime.latestSnapshot
    }

    private var timeRangeBinding: Binding<ChartTimeRange> {
        Binding(
            get: { store.settings.chartTimeRange },
            set: { store.settings.chartTimeRange = $0 }
        )
    }

    private var statusColor: Color {
        DetailDashboardHelpers.statusColor(for: runtime.connectionState)
    }

    private var cpuSummaryText: String {
        guard let info = staticInfo else { return "--" }
        let model = info.cpuModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty {
            return info.coreSummary
        }
        return "\(model) · \(info.coreSummary)"
    }

    private var ipSummaryText: String {
        guard let ips = staticInfo?.interfaceIPs, !ips.isEmpty else {
            return "--"
        }
        return ips.joined(separator: ", ")
    }

    private var lastUpdatedText: String {
        guard let updated = runtime.lastUpdated else { return "--" }
        return DetailDashboardHelpers.formatPreciseTime(updated)
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                topBar

                Divider()
                    .opacity(0.6)

                metadataGrid

                if !runtime.config.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "note.text")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(runtime.config.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                titleCluster
                Spacer(minLength: 12)
                controlsCluster
            }

            VStack(alignment: .leading, spacing: 10) {
                titleCluster
                controlsCluster
            }
        }
    }

    private var titleCluster: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(runtime.config.name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)

            Text(runtime.config.displayGroup)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())

            statusPill
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)

            Text(runtime.connectionState.statusLabel)
                .font(.caption.weight(.medium))
                .monospacedDigit()

            if runtime.connectionState.isConnected, let latency = snapshot?.latencyMs {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(formatLatency(latency))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(statusColor.opacity(0.12), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(statusColor.opacity(0.28), lineWidth: 0.75)
        )
    }

    private var controlsCluster: some View {
        HStack(spacing: 10) {
            Picker("趋势窗口", selection: timeRangeBinding) {
                ForEach(ChartTimeRange.allCases) { range in
                    Text(range.label).tag(range)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
            .help("切换下方所有实时趋势图的时间窗口")

            Button {
                store.reconnectServer(id: runtime.id)
            } label: {
                Label("立即重连", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help("重新建立到此服务器的 SSH 监控会话")
        }
    }

    private var metadataGrid: some View {
        let columns = [
            GridItem(.adaptive(minimum: 205, maximum: 340), spacing: 12, alignment: .topLeading)
        ]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            MetadataItemView(
                icon: "desktopcomputer",
                label: "主机名",
                value: staticInfo?.hostname ?? "--",
                monospaced: true
            )

            MetadataItemView(
                icon: "opticaldisc",
                label: "操作系统",
                value: staticInfo?.osDisplayString ?? "--"
            )

            MetadataItemView(
                icon: "gearshape.2",
                label: "内核版本",
                value: staticInfo?.kernelVersion ?? "--",
                monospaced: true
            )

            MetadataItemView(
                icon: "cpu",
                label: "系统架构",
                value: staticInfo?.architecture ?? "--",
                monospaced: true
            )

            MetadataItemView(
                icon: "square.stack.3d.up",
                label: "处理器与核心",
                value: cpuSummaryText,
                monospaced: true
            )

            MetadataItemView(
                icon: "terminal",
                label: "SSH 目标地址",
                value: sshTargetDisplay,
                monospaced: true
            )

            MetadataItemView(
                icon: "network",
                label: "网卡本机 IP",
                value: ipSummaryText,
                monospaced: true
            )

            MetadataItemView(
                icon: "clock",
                label: "运行时长 (Uptime)",
                value: snapshot.map { formatUptime($0.uptimeSeconds) } ?? "--",
                monospaced: true
            )

            MetadataItemView(
                icon: "arrow.triangle.2.circlepath",
                label: "最后更新时间",
                value: lastUpdatedText,
                monospaced: true
            )
        }
    }

    private var sshTargetDisplay: String {
        if let jump = runtime.config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jump.isEmpty {
            return "\(runtime.config.displayAddress) (经 \(jump))"
        }
        return runtime.config.displayAddress
    }
}

private struct MetadataItemView: View {
    let icon: String
    let label: String
    let value: String
    var monospaced: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Text(value)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(value)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

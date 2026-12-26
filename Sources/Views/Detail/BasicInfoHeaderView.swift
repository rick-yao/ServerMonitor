import SwiftUI

/// Compact two-line cockpit header displaying host identity, OS/kernel/CPU/IP/uptime, window picker, and reconnect.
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
        return "\(model) (\(info.coreSummary))"
    }

    private var ipSummaryText: String {
        guard let ips = staticInfo?.interfaceIPs, !ips.isEmpty else {
            return "--"
        }
        if ips.count <= 2 {
            return ips.joined(separator: ", ")
        }
        return "\(ips.prefix(2).joined(separator: ", ")) +\(ips.count - 2)"
    }

    private var fullIPList: String {
        staticInfo?.interfaceIPs.joined(separator: ", ") ?? "--"
    }

    private var lastUpdatedText: String {
        guard let updated = runtime.lastUpdated else { return "--" }
        return DetailDashboardHelpers.formatPreciseTime(updated)
    }

    private var sshTargetDisplay: String {
        if let jump = runtime.config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jump.isEmpty {
            return "\(runtime.config.displayAddress) 经 \(jump)"
        }
        return runtime.config.displayAddress
    }

    var body: some View {
        DetailCardContainer(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                // Row 1: Identity + status + primary system badges + controls
                HStack(alignment: .center, spacing: 9) {
                    Text(runtime.config.name)
                        .font(AppTypography.pageTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(runtime.config.displayGroup)
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())

                    statusPill

                    if let info = staticInfo {
                        Divider()
                            .frame(height: 14)

                        inlineMeta(icon: "desktopcomputer", text: info.hostname)
                        inlineMeta(icon: "opticaldisc", text: info.osDisplayString)
                        inlineMeta(icon: "gearshape.2", text: "\(info.kernelVersion) · \(info.architecture)")
                    }

                    Spacer(minLength: 8)

                    Picker("趋势窗口", selection: timeRangeBinding) {
                        ForEach(ChartTimeRange.allCases) { range in
                            Text(range.label).tag(range)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 185)
                    .help("切换下方所有实时趋势图的时间窗口")

                    let isPinned = store.isServerPinned(runtime.id)
                    Button {
                        store.togglePinServer(id: runtime.id)
                    } label: {
                        Label(isPinned ? "已置顶" : "置顶", systemImage: isPinned ? "pin.fill" : "pin")
                    }
                    .buttonStyle(.bordered)
                    .tint(isPinned ? .accentColor : nil)
                    .controlSize(.small)
                    .help(isPinned ? "取消菜单栏置顶" : "置顶到菜单栏（仅可置顶 1 台，点击顶部图标优先展示运行信息）")

                    Button {
                        store.reconnectServer(id: runtime.id)
                    } label: {
                        Label("重连", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("重新建立到此服务器的 SSH 监控会话")
                }

                // Row 2: Dense hardware / network / uptime strip
                HStack(alignment: .center, spacing: 12) {
                    inlineMeta(icon: "cpu", label: "CPU", text: cpuSummaryText)
                    inlineMeta(icon: "terminal", label: "SSH", text: sshTargetDisplay)
                    inlineMeta(icon: "network", label: "IP", text: ipSummaryText, tooltip: fullIPList)

                    Spacer(minLength: 8)

                    inlineMeta(
                        icon: "clock",
                        label: "运行",
                        text: snapshot.map { formatUptime($0.uptimeSeconds) } ?? "--"
                    )
                    inlineMeta(icon: "arrow.triangle.2.circlepath", label: "更新", text: lastUpdatedText)

                    if !runtime.config.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Image(systemName: "note.text")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help(runtime.config.notes)
                    }
                }
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)

            Text(runtime.connectionState.statusLabel)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()

            if runtime.connectionState.isConnected, let latency = snapshot?.latencyMs {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(formatLatency(latency))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(statusColor.opacity(0.12), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(statusColor.opacity(0.28), lineWidth: 0.75)
        )
    }

    private func inlineMeta(icon: String, label: String? = nil, text: String, tooltip: String? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            if let label {
                Text(label)
                    .font(AppTypography.fieldLabel)
                    .foregroundStyle(.secondary)
            }
            Text(text)
                .font(AppTypography.codeMeta)
                .foregroundStyle(.primary.opacity(0.92))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .help(tooltip ?? text)
    }
}

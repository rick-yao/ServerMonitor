import AppKit
import SwiftUI

/// Compact two-line cockpit header displaying host identity, OS/kernel/CPU/IP/uptime, window picker, and reconnect.
/// Every metadata item supports single-click copy to clipboard with brief visual confirmation.
struct BasicInfoHeaderView: View {
    let runtime: ServerRuntimeState
    let store: MonitorStore

    @State private var copiedItemID: String?
    @State private var hoveredItemID: String?
    @State private var copyResetTask: Task<Void, Never>?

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
        staticInfo?.interfaceIPs.joined(separator: ", ") ?? ""
    }

    private var lastUpdatedText: String {
        guard let updated = runtime.lastUpdated else { return "--" }
        return DetailDashboardHelpers.formatPreciseTime(updated)
    }

    private var uptimeText: String {
        snapshot.map { formatUptime($0.uptimeSeconds) } ?? "--"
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
                    copyableChip(id: "name", copyValue: runtime.config.name) { isCopied in
                        HStack(spacing: 5) {
                            Text(runtime.config.name)
                                .font(AppTypography.pageTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isCopied {
                                copiedCheckmark
                            }
                        }
                    }

                    copyableChip(id: "group", copyValue: runtime.config.displayGroup) { isCopied in
                        HStack(spacing: 4) {
                            Text(isCopied ? "已复制" : runtime.config.displayGroup)
                                .font(AppTypography.microBadge)
                                .foregroundStyle(isCopied ? Color.green : Color.secondary)
                            if isCopied {
                                copiedCheckmark
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            (isCopied ? Color.green.opacity(0.14) : Color.primary.opacity(0.06)),
                            in: Capsule()
                        )
                    }

                    statusPill

                    if let info = staticInfo {
                        Divider()
                            .frame(height: 14)

                        inlineMeta(id: "hostname", icon: "desktopcomputer", text: info.hostname, copyValue: info.hostname)
                        inlineMeta(id: "os", icon: "opticaldisc", text: info.osDisplayString, copyValue: info.osDisplayString)
                        inlineMeta(
                            id: "kernel",
                            icon: "gearshape.2",
                            text: "\(info.kernelVersion) · \(info.architecture)",
                            copyValue: "\(info.kernelVersion) \(info.architecture)"
                        )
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
                    LiquidGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                store.togglePinServer(id: runtime.id)
                            } label: {
                                Label(isPinned ? "已置顶" : "置顶", systemImage: isPinned ? "pin.fill" : "pin")
                            }
                            .liquidGlassButton(prominent: isPinned)
                            .tint(isPinned ? .accentColor : nil)
                            .controlSize(.small)
                            .help(isPinned ? "取消菜单栏置顶" : "置顶到菜单栏（仅可置顶 1 台，点击顶部图标优先展示运行信息）")

                            Button {
                                store.reconnectServer(id: runtime.id)
                            } label: {
                                Label("重连", systemImage: "arrow.clockwise")
                            }
                            .liquidGlassButton()
                            .controlSize(.small)
                            .help("重新建立到此服务器的 SSH 监控会话")
                        }
                    }
                }

                // Row 2: Dense hardware / network / uptime strip
                HStack(alignment: .center, spacing: 10) {
                    inlineMeta(
                        id: "cpu",
                        icon: "cpu",
                        label: "CPU",
                        text: cpuSummaryText,
                        copyValue: cpuSummaryText == "--" ? nil : cpuSummaryText
                    )
                    inlineMeta(
                        id: "ssh",
                        icon: "terminal",
                        label: "SSH",
                        text: sshTargetDisplay,
                        copyValue: runtime.config.displayAddress
                    )
                    inlineMeta(
                        id: "ip",
                        icon: "network",
                        label: "IP",
                        text: ipSummaryText,
                        copyValue: fullIPList.isEmpty ? nil : fullIPList,
                        tooltip: fullIPList.isEmpty ? nil : "点击复制全部 IP：\(fullIPList)"
                    )

                    Spacer(minLength: 8)

                    inlineMeta(
                        id: "uptime",
                        icon: "clock",
                        label: "运行",
                        text: uptimeText,
                        copyValue: uptimeText == "--" ? nil : uptimeText
                    )
                    inlineMeta(
                        id: "updated",
                        icon: "arrow.triangle.2.circlepath",
                        label: "更新",
                        text: lastUpdatedText,
                        copyValue: lastUpdatedText == "--" ? nil : lastUpdatedText
                    )

                    let notes = runtime.config.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !notes.isEmpty {
                        copyableChip(id: "notes", copyValue: notes, tooltip: "点击复制备注：\(notes)") { isCopied in
                            Image(systemName: isCopied ? "checkmark.circle.fill" : "note.text")
                                .font(.caption2)
                                .foregroundStyle(isCopied ? Color.green : Color.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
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
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .liquidGlassCapsule(tint: statusColor.opacity(0.16))
    }

    private var copiedCheckmark: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.green)
    }

    @ViewBuilder
    private func copyableChip<Content: View>(
        id: String,
        copyValue: String?,
        tooltip: String? = nil,
        @ViewBuilder content: (_ isCopied: Bool) -> Content
    ) -> some View {
        let isCopied = copiedItemID == id
        let isHovered = hoveredItemID == id
        let trimmed = copyValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canCopy = (trimmed?.isEmpty == false)

        if canCopy, let value = trimmed {
            Button {
                copyToPasteboard(value, itemID: id)
            } label: {
                content(isCopied)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isHovered && !isCopied ? Color.primary.opacity(0.06) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering {
                    hoveredItemID = id
                } else if hoveredItemID == id {
                    hoveredItemID = nil
                }
            }
            .help(tooltip ?? "点击复制：\(value)")
        } else {
            content(false)
        }
    }

    private func inlineMeta(
        id: String,
        icon: String,
        label: String? = nil,
        text: String,
        copyValue: String? = nil,
        tooltip: String? = nil
    ) -> some View {
        copyableChip(id: id, copyValue: copyValue, tooltip: tooltip) { isCopied in
            HStack(spacing: 4) {
                Image(systemName: isCopied ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isCopied ? Color.green : Color.secondary.opacity(0.65))
                if let label {
                    Text(label)
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                }
                Text(isCopied ? "已复制" : text)
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(isCopied ? Color.green : Color.primary.opacity(0.92))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
    }

    private func copyToPasteboard(_ text: String, itemID: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        copiedItemID = itemID
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            if copiedItemID == itemID {
                copiedItemID = nil
            }
        }
    }
}

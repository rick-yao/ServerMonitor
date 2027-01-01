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
    @State private var isWideHeader: Bool = true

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
        DetailCardContainer(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                // Row 1: Identity + status + controls (discrete breakpoint avoids ViewThatFits double-pass)
                if isWideHeader {
                    HStack(alignment: .center, spacing: 9) {
                        identityHeaderGroup
                        Spacer(minLength: 8)
                        headerControlsGroup
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            identityHeaderGroup
                            Spacer(minLength: 0)
                        }
                        HStack(alignment: .center, spacing: 8) {
                            headerControlsGroup
                            Spacer(minLength: 0)
                        }
                    }
                }

                // Row 2+: Auto-wrapping flow layout of copyable metadata items (zero truncation, zero width jump on copy)
                MetadataFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                    if let info = staticInfo {
                        inlineMeta(id: "hostname", icon: "desktopcomputer", text: info.hostname, copyValue: info.hostname)
                        inlineMeta(id: "os", icon: "opticaldisc", text: info.osDisplayString, copyValue: info.osDisplayString)
                        inlineMeta(
                            id: "kernel",
                            icon: "gearshape.2",
                            text: "\(info.kernelVersion) · \(info.architecture)",
                            copyValue: "\(info.kernelVersion) \(info.architecture)"
                        )
                    }

                    inlineMeta(
                        id: "cpu",
                        icon: "cpu",
                        label: "CPU",
                        text: cpuSummaryText,
                        copyValue: cpuSummaryText == "--" ? nil : cpuSummaryText
                    )
                    if runtime.config.isLocalHost {
                        inlineMeta(
                            id: "source",
                            icon: "laptopcomputer",
                            label: "采集",
                            text: "macOS 本地系统接口（免 SSH）",
                            copyValue: nil
                        )
                    } else {
                        inlineMeta(
                            id: "ssh",
                            icon: "terminal",
                            label: "SSH",
                            text: sshTargetDisplay,
                            copyValue: runtime.config.displayAddress
                        )
                    }
                    inlineMeta(
                        id: "ip",
                        icon: "network",
                        label: "IP",
                        text: ipSummaryText,
                        copyValue: fullIPList.isEmpty ? nil : fullIPList,
                        tooltip: fullIPList.isEmpty ? nil : "点击复制全部 IP：\(fullIPList)"
                    )
                    inlineMeta(
                        id: "uptime",
                        icon: "clock",
                        label: "运行",
                        text: uptimeText,
                        copyValue: uptimeText == "--" ? nil : uptimeText
                    )
                    if let thermal = snapshot?.thermal, let primaryTemp = thermal.primaryCelsius {
                        let tempSummary = thermal.sensors.isEmpty
                            ? "\(thermal.primaryLabel) \(formatTemperature(primaryTemp, decimals: 1))"
                            : thermal.sensors.map { "\($0.name) \(formatTemperature($0.celsius, decimals: 1))" }.joined(separator: " · ")
                        inlineMeta(
                            id: "thermal",
                            icon: "thermometer.medium",
                            label: "温度",
                            text: formatTemperature(primaryTemp),
                            copyValue: tempSummary,
                            tooltip: "点击复制温度明细：\(tempSummary)",
                            valueColor: MetricPalette.temperatureColor(primaryTemp)
                        )
                    }
                    inlineMeta(
                        id: "updated",
                        icon: "arrow.triangle.2.circlepath",
                        label: "更新",
                        text: lastUpdatedText,
                        copyValue: lastUpdatedText == "--" ? nil : lastUpdatedText
                    )

                    let notes = runtime.config.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !notes.isEmpty {
                        inlineMeta(
                            id: "notes",
                            icon: "note.text",
                            label: "备注",
                            text: notes,
                            copyValue: notes,
                            tooltip: "点击复制备注：\(notes)"
                        )
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width >= 680
            } action: { wide in
                if wide != isWideHeader {
                    isWideHeader = wide
                }
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private var identityHeaderGroup: some View {
        HStack(alignment: .center, spacing: 8) {
            if runtime.config.isLocalHost {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.indigo, Color.teal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 24, height: 24)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            copyableChip(id: "name", copyValue: runtime.config.name) { _ in
                Text(runtime.config.name)
                    .font(AppTypography.pageTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            if runtime.config.isLocalHost {
                Text("本机 · 固定")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(Color.indigo)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.indigo.opacity(0.13), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                copyableChip(id: "group", copyValue: runtime.config.displayGroup) { isCopied in
                    Text(runtime.config.displayGroup)
                        .font(AppTypography.microBadge)
                        .foregroundStyle(isCopied ? Color.green : Color.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (isCopied ? Color.green.opacity(0.14) : Color.primary.opacity(0.06)),
                            in: Capsule()
                        )
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            statusPill
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var headerControlsGroup: some View {
        HStack(alignment: .center, spacing: 8) {
            Picker("趋势窗口", selection: timeRangeBinding) {
                ForEach(ChartTimeRange.allCases) { range in
                    Text(range.label).tag(range)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .frame(width: 192)
            .pointingHandCursor()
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
                        Label(runtime.config.isLocalHost ? "刷新" : "重连", systemImage: "arrow.clockwise")
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .help(runtime.config.isLocalHost ? "重新初始化本机指标采样" : "重新建立到此服务器的 SSH 监控会话")
                }
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(runtime.config.isLocalHost ? Color.teal : statusColor)
                .frame(width: 7, height: 7)

            Text(runtime.config.isLocalHost ? "本地直采" : runtime.connectionState.statusLabel)
                .font(AppTypography.pillValue)
                .monospacedDigit()

            if !runtime.config.isLocalHost, runtime.connectionState.isConnected, let latency = snapshot?.latencyMs {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(formatLatency(latency))
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .liquidGlassCapsule(tint: (runtime.config.isLocalHost ? Color.teal : statusColor).opacity(0.16))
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
                    .opacity(isCopied ? 0.28 : 1.0)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isCopied
                                    ? Color.green.opacity(0.14)
                                    : (isHovered ? Color.primary.opacity(0.075) : Color.clear)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isCopied ? Color.green.opacity(0.45) : Color.clear, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    )
                    .overlay {
                        if isCopied {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("已复制")
                                    .font(AppTypography.microBadge.weight(.semibold))
                            }
                            .foregroundStyle(.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.green.opacity(0.45), lineWidth: 0.75)
                            )
                            .fixedSize()
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .animation(.easeOut(duration: 0.14), value: isCopied)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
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
        tooltip: String? = nil,
        valueColor: Color? = nil
    ) -> some View {
        copyableChip(id: id, copyValue: copyValue, tooltip: tooltip) { isCopied in
            HStack(spacing: 4.5) {
                Image(systemName: isCopied ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 12))
                    .foregroundStyle(isCopied ? Color.green : (valueColor ?? Color.secondary.opacity(0.7)))
                    .frame(width: 14, alignment: .center)
                if let label {
                    Text(label)
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                }
                Text(text)
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(valueColor ?? Color.primary.opacity(0.92))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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

/// Auto-wrapping horizontal flow layout so metadata chips wrap cleanly to additional lines
/// instead of truncating into ellipses when fonts are larger or the window is narrower.
/// Caches subview measurements across `sizeThatFits` and `placeSubviews` to avoid double measurement during live resize.
struct MetadataFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6

    struct Cache {
        var lastMaxWidth: CGFloat = -1
        var itemSizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.lastMaxWidth = -1
    }

    private func measuredSizes(maxWidth: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGSize] {
        if abs(cache.lastMaxWidth - maxWidth) < 0.5, cache.itemSizes.count == subviews.count {
            return cache.itemSizes
        }
        let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(itemProposal) }
        cache.lastMaxWidth = maxWidth
        cache.itemSizes = sizes
        return sizes
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = measuredSizes(maxWidth: maxWidth, subviews: subviews, cache: &cache)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for size in sizes {
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }

            usedWidth = max(usedWidth, currentX + size.width)
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let maxWidth = bounds.width
        let sizes = measuredSizes(maxWidth: maxWidth, subviews: subviews, cache: &cache)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = sizes[index]
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }

            subview.place(
                at: CGPoint(x: bounds.minX + currentX, y: bounds.minY + currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )

            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}

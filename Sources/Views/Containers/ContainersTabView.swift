import ServerMonitorCore
import SwiftUI

/// Top-level macOS "容器" tab aggregating containers detected across all monitored servers.
/// Matches `OverviewWallView` Liquid Glass design language while isolating updates via `containersRevision`.
struct ContainersTabView: View {
    private enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case running = "运行中"
        case stopped = "已停止"
        case abnormal = "异常"
        var id: String { rawValue }
    }

    private struct SelectedContainer: Equatable {
        let serverId: UUID
        let containerId: String
        let snapshot: ContainerEntry?
    }

    private struct PendingActionConfirmation: Identifiable {
        let id = UUID()
        let serverId: UUID
        let serverName: String
        let containerId: String
        let containerName: String
        let action: ContainerAction
    }

    @Bindable var store: MonitorStore

    @State private var statusFilter: StatusFilter = .all
    @State private var selectedServerFilter: UUID?
    @State private var searchText: String = ""
    @State private var isCompactSummaryBar: Bool = false
    @State private var selectedContainer: SelectedContainer?
    @State private var pendingConfirmation: PendingActionConfirmation?
    @State private var actionErrorBanner: String?

    private var serversWithRuntime: [ServerRuntimeState] {
        store.orderedServersForContainers.filter { server in
            server.latestContainers.hasRuntime
        }
    }

    private var filteredServers: [ServerRuntimeState] {
        if let filterID = selectedServerFilter {
            return serversWithRuntime.filter { $0.id == filterID }
        }
        return serversWithRuntime
    }

    private var selectedServerLabel: String {
        if let id = selectedServerFilter,
           let match = serversWithRuntime.first(where: { $0.id == id }) {
            return match.config.name
        }
        return "全部主机"
    }

    var body: some View {
        Group {
            if let selection = selectedContainer,
               let targetServer = store.servers.first(where: { $0.id == selection.serverId }) {
                ContainerDetailView(
                    store: store,
                    server: targetServer,
                    containerId: selection.containerId,
                    initialSnapshot: selection.snapshot,
                    onBack: {
                        selectedContainer = nil
                    }
                )
            } else {
                overviewListContent
            }
        }
        .alert(
            pendingConfirmation.map { $0.action.confirmationTitle(containerName: $0.containerName) } ?? "",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            presenting: pendingConfirmation
        ) { item in
            Button("取消", role: .cancel) {
                pendingConfirmation = nil
            }
            Button(
                item.action.label,
                role: item.action.isDestructive ? .destructive : nil
            ) {
                let target = item
                pendingConfirmation = nil
                executeAction(target.action, containerId: target.containerId, serverId: target.serverId)
            }
        } message: { item in
            Text(item.action.confirmationMessage(containerName: item.containerName, serverName: item.serverName))
        }
    }

    // MARK: - Overview List Content

    private var overviewListContent: some View {
        Group {
            if serversWithRuntime.isEmpty {
                emptyContainersView
            } else {
                VStack(spacing: 0) {
                    summaryBar
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 4)

                    if let error = actionErrorBanner {
                        errorNoticeBanner(error)
                            .padding(.horizontal, 14)
                            .padding(.top, 6)
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(filteredServers) { server in
                                ServerContainersGroupCard(
                                    server: server,
                                    store: store,
                                    statusFilter: statusFilter,
                                    searchText: searchText,
                                    onSelectContainer: { entry in
                                        selectedContainer = SelectedContainer(
                                            serverId: server.id,
                                            containerId: entry.id,
                                            snapshot: entry
                                        )
                                    },
                                    onRequestAction: { action, entry in
                                        handleActionRequest(action, entry: entry, server: server)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LiquidGlassCanvasBackground())
        .navigationTitle("容器")
    }

    // MARK: - Floating Liquid Glass Summary Bar (Matches OverviewWallView)

    private var summaryBar: some View {
        Group {
            if isCompactSummaryBar {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        summaryMetricsStrip
                        Spacer(minLength: 0)
                        if serversWithRuntime.count > 1 {
                            hostFilterMenu
                        }
                    }
                    HStack(spacing: 10) {
                        statusFilterPicker
                        summarySearchField(width: nil)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    summaryMetricsStrip
                    Spacer(minLength: 8)
                    if serversWithRuntime.count > 1 {
                        hostFilterMenu
                    }
                    statusFilterPicker
                    summarySearchField(width: 175)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: 16)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 760
        } action: { compact in
            if compact != isCompactSummaryBar {
                isCompactSummaryBar = compact
            }
        }
    }

    private var summaryMetricsStrip: some View {
        let totals = store.containerTotals
        return LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                summaryMetricPill(title: "运行", value: totals.running, dotColor: .green)
                summaryMetricPill(title: "停止", value: totals.stopped, dotColor: .secondary)
                if totals.abnormal > 0 {
                    summaryMetricPill(title: "异常", value: totals.abnormal, dotColor: .orange)
                }
                summaryMetricPill(title: "全部", value: totals.total, dotColor: .accentColor)
            }
        }
    }

    private func summaryMetricPill(title: String, value: Int, dotColor: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(title)
                .font(AppTypography.fieldLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("\(value)")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    private var hostFilterMenu: some View {
        Menu {
            Button {
                selectedServerFilter = nil
            } label: {
                HStack {
                    Text("全部主机")
                    if selectedServerFilter == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Divider()
            ForEach(serversWithRuntime) { s in
                Button {
                    selectedServerFilter = s.id
                } label: {
                    HStack {
                        Text(s.config.name)
                        if selectedServerFilter == s.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "server.rack")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(selectedServerFilter == nil ? Color.secondary : Color.accentColor)
                Text(selectedServerLabel)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .liquidGlassCapsule(
            tint: selectedServerFilter == nil ? nil : Color.accentColor.opacity(0.16),
            interactive: true
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    selectedServerFilter == nil
                        ? Color.primary.opacity(0.10)
                        : Color.accentColor.opacity(0.24),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        )
        .fixedSize(horizontal: true, vertical: false)
        .pointingHandCursor()
    }

    private var statusFilterPicker: some View {
        LiquidGlassSegmentedControl(
            options: StatusFilter.allCases,
            selection: $statusFilter,
            label: \.rawValue,
            controlSize: .small
        )
    }

    private func summarySearchField(width: CGFloat?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.caption)
            TextField("筛选容器、镜像或端口…", text: $searchText)
                .textFieldStyle(.plain)
                .textContentType(nil)
                .autocorrectionDisabled(true)
                .font(.callout)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minWidth: width ?? 120, maxWidth: width ?? .infinity)
        .background(Color.primary.opacity(0.055), in: Capsule())
    }

    private func errorNoticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                actionErrorBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: 12, tint: Color.orange.opacity(0.14))
    }

    private var emptyContainersView: some View {
        VStack(spacing: 18) {
            ZStack {
                Color.clear
                    .frame(width: 80, height: 80)
                    .liquidGlassCard(cornerRadius: 22, tint: Color.accentColor.opacity(0.12))
                Image(systemName: "shippingbox")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.tint)
            }
            VStack(spacing: 6) {
                Text("暂未检测到容器")
                    .font(.title2.weight(.semibold))
                Text("当已连接的服务器或本机运行 Docker / Podman 时，所有容器会自动聚合显示在此处。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func handleActionRequest(
        _ action: ContainerAction,
        entry: ContainerEntry,
        server: ServerRuntimeState
    ) {
        if action.requiresConfirmation {
            pendingConfirmation = PendingActionConfirmation(
                serverId: server.id,
                serverName: server.config.name,
                containerId: entry.id,
                containerName: entry.name,
                action: action
            )
        } else {
            executeAction(action, containerId: entry.id, serverId: server.id)
        }
    }

    private func executeAction(_ action: ContainerAction, containerId: String, serverId: UUID) {
        actionErrorBanner = nil
        Task {
            let result = await store.performContainerAction(action, containerId: containerId, on: serverId)
            if case .failure(let error) = result {
                actionErrorBanner = "\(action.label)失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Per-Server Group Section (Isolated Observation)

    private struct ServerContainersGroupCard: View {
        let server: ServerRuntimeState
        let store: MonitorStore
        let statusFilter: StatusFilter
        let searchText: String
        let onSelectContainer: (ContainerEntry) -> Void
        let onRequestAction: (ContainerAction, ContainerEntry) -> Void

        private var summary: ContainerSummary {
            server.latestContainers
        }

        private var matchingContainers: [ContainerEntry] {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered = summary.containers.filter { c in
                switch statusFilter {
                case .all:
                    break
                case .running:
                    guard c.state.isRunning || c.state == .paused else { return false }
                case .stopped:
                    guard !c.state.isRunning && c.state != .paused && !c.state.isAbnormal else { return false }
                case .abnormal:
                    guard c.state.isAbnormal || c.isUnhealthy else { return false }
                }
                guard !query.isEmpty else { return true }
                return c.name.localizedStandardContains(query)
                    || c.image.localizedStandardContains(query)
                    || c.ports.localizedStandardContains(query)
                    || c.id.localizedStandardContains(query)
                    || server.config.name.localizedStandardContains(query)
            }
            return filtered.sorted { lhs, rhs in
                let lRank = sortRank(lhs)
                let rRank = sortRank(rhs)
                if lRank != rRank { return lRank < rRank }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }

        var body: some View {
            let rows = matchingContainers
            let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || statusFilter != .all

            if !(isSearching && rows.isEmpty && summary.availability == .ok) {
                DetailCardContainer {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            ConnectionStatusDot(state: server.connectionState, size: 7)
                            Text(server.config.name)
                                .font(AppTypography.sectionTitle)
                            if let rt = summary.runtime {
                                Text(rt.displayName)
                                    .font(AppTypography.microBadge)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.quaternary.opacity(0.75), in: Capsule())
                            }
                            Spacer()
                            if summary.availability == .ok {
                                HStack(spacing: 6) {
                                    InlineMetricCounter(label: "运行", value: "\(summary.runningCount)", color: .green)
                                    if summary.abnormalCount > 0 {
                                        InlineMetricCounter(label: "异常", value: "\(summary.abnormalCount)", color: .orange)
                                    }
                                    InlineMetricCounter(label: "总计", value: "\(summary.totalCount)", color: .blue)
                                }
                            } else {
                                InlineMetricCounter(label: availabilityLabel(summary.availability), value: summary.runtime?.displayName ?? "容器", color: .orange)
                            }
                        }

                        switch summary.availability {
                        case .ok:
                            if rows.isEmpty {
                                Text("该主机当前没有容器")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 6)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, entry in
                                        if idx > 0 {
                                            Divider().opacity(0.38)
                                        }
                                        ContainerOverviewRow(
                                            entry: entry,
                                            isServerConnected: server.connectionState.isConnected,
                                            inFlightAction: store.containerInFlightAction(serverId: server.id, containerId: entry.id),
                                            onSelect: { onSelectContainer(entry) },
                                            onAction: { action in onRequestAction(action, entry) }
                                        )
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.75)
                                        .allowsHitTesting(false)
                                )
                            }
                        case .permissionDenied:
                            Text("当前 SSH 用户无权访问容器守护进程，请将用户加入 docker 组。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        case .daemonStopped:
                            Text("容器守护进程未运行。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .error:
                            Text(summary.errorDetail ?? "获取容器状态失败。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        case .unavailable:
                            EmptyView()
                        }
                    }
                }
            }
        }

        private func sortRank(_ c: ContainerEntry) -> Int {
            if c.isUnhealthy || c.state == .restarting { return 0 }
            switch c.state {
            case .running: return 1
            case .paused: return 2
            case .dead: return 3
            case .exited: return 4
            case .created: return 5
            case .restarting: return 0
            case .unknown: return 6
            }
        }

        private func availabilityLabel(_ status: ContainerStatusAvailability) -> String {
            switch status {
            case .permissionDenied: return "权限不足"
            case .daemonStopped: return "服务未运行"
            case .error: return "采集异常"
            case .ok, .unavailable: return ""
            }
        }
    }

    // MARK: - Compact Container Row (Essential Info + Refined Quick Action Circles)

    private struct ContainerOverviewRow: View {
        let entry: ContainerEntry
        let isServerConnected: Bool
        let inFlightAction: ContainerAction?
        let onSelect: () -> Void
        let onAction: (ContainerAction) -> Void

        @State private var isHovering = false

        var body: some View {
            HStack(spacing: 10) {
                Button(action: onSelect) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7.5, height: 7.5)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.name)
                                    .font(AppTypography.rowPrimary)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if let health = entry.healthBadge {
                                    Text(health == "healthy" ? "健康" : (health == "unhealthy" ? "异常" : "启动中"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(health == "healthy" ? .green : (health == "unhealthy" ? .red : .orange))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(
                                            (health == "healthy" ? Color.green : (health == "unhealthy" ? Color.red : Color.orange))
                                                .opacity(0.13),
                                            in: Capsule()
                                        )
                                }
                            }

                            HStack(spacing: 8) {
                                Text(entry.image)
                                    .font(AppTypography.microBadge)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if entry.compactPorts != "--" {
                                    Text("·  \(entry.compactPorts)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                        .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                        Text(entry.statusText.isEmpty ? entry.state.label : entry.statusText)
                            .font(AppTypography.rowSecondary)
                            .foregroundStyle(entry.state.isRunning ? Color.primary.opacity(0.88) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: 128, alignment: .leading)

                        Text(entry.cpuPercent.map { MetricFormatters.formatPercent($0, decimals: 1) } ?? "--")
                            .font(AppTypography.metricValue)
                            .foregroundStyle(entry.cpuPercent.map { MetricPalette.processCpuColor($0) } ?? .secondary)
                            .frame(width: 58, alignment: .trailing)

                        Text(entry.memoryUsedBytes.map { MetricFormatters.formatBytes($0) } ?? "--")
                            .font(AppTypography.metricValue)
                            .foregroundStyle(entry.memoryPercent.map { MetricPalette.processMemoryColor($0) } ?? .secondary)
                            .frame(width: 74, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()

                // Refined circular hover-tinted action buttons (no clunky bordered mini boxes)
                HStack(spacing: 6) {
                    if let active = inFlightAction {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        }
                        .frame(width: 60, height: 26)
                        .help(active.inProgressLabel)
                    } else if !entry.state.isRunning {
                        SoftCircleActionButton(
                            systemImage: "play.fill",
                            tint: .green,
                            tooltip: "启动容器",
                            isEnabled: isServerConnected
                        ) {
                            onAction(.start)
                        }
                    } else {
                        SoftCircleActionButton(
                            systemImage: "arrow.clockwise",
                            tint: .accentColor,
                            tooltip: "重启容器",
                            isEnabled: isServerConnected
                        ) {
                            onAction(.restart)
                        }

                        SoftCircleActionButton(
                            systemImage: "stop.fill",
                            tint: .red,
                            tooltip: "停止容器",
                            isEnabled: isServerConnected
                        ) {
                            onAction(.stop)
                        }
                    }
                }
                .frame(width: 64, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isHovering ? .secondary : .tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(isHovering ? Color.primary.opacity(0.045) : Color.clear)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
        }

        private var dotColor: Color {
            if entry.isUnhealthy { return .red }
            switch entry.state {
            case .running: return .green
            case .paused: return .yellow
            case .restarting: return .orange
            case .dead: return .red
            case .exited, .created, .unknown: return .secondary
            }
        }
    }
}

/// Lightweight circular hover-tinted icon button (zero NSGlassEffectView per row so 50+ row lists stay 120fps).
struct SoftCircleActionButton: View {
    let systemImage: String
    let tint: Color
    let tooltip: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isEnabled ? tint : Color.secondary.opacity(0.45))
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(
                            isEnabled
                                ? tint.opacity(isHovering ? 0.22 : 0.10)
                                : Color.primary.opacity(0.03)
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isEnabled && isHovering ? tint.opacity(0.38) : Color.clear,
                            lineWidth: 0.75
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .pointingHandCursor(isEnabled)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tooltip)
    }
}

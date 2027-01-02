import SwiftUI
import UniformTypeIdentifiers

struct OverviewWallView: View {
    @Bindable var store: MonitorStore

    @State private var filterStatus: StatusFilter = .all
    @State private var quickSearchText: String = ""
    @State private var serverPendingDelete: ServerConfig?
    @State private var draggingServerID: UUID?
    @State private var isCompactSummaryBar: Bool = false

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case online = "在线"
        case attention = "离线/重连"

        var id: String { rawValue }
    }

    init(store: MonitorStore) {
        self.store = store
    }

    private var filteredLocalHost: ServerRuntimeState? {
        guard let local = store.localHostServer else { return nil }
        let matchesStatus: Bool = switch filterStatus {
        case .all:
            true
        case .online:
            local.connectionState.isConnected
        case .attention:
            !local.connectionState.isConnected
        }
        guard matchesStatus else { return nil }
        let query = quickSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return local }
        let matchesQuery = local.config.name.localizedStandardContains(query)
            || "本机".localizedStandardContains(query)
            || "macos".localizedStandardContains(query)
            || (local.staticInfo?.hostname.localizedStandardContains(query) ?? false)
            || (local.staticInfo?.cpuModel.localizedStandardContains(query) ?? false)
        return matchesQuery ? local : nil
    }

    private var orderedServers: [ServerRuntimeState] {
        store.groupedServers.flatMap(\.servers)
    }

    private var filteredServers: [ServerRuntimeState] {
        let query = quickSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return orderedServers.filter { server in
            let matchesStatus: Bool = switch filterStatus {
            case .all:
                true
            case .online:
                server.connectionState.isConnected
            case .attention:
                !server.connectionState.isConnected
            }
            guard matchesStatus else { return false }
            guard !query.isEmpty else { return true }
            return server.config.name.localizedStandardContains(query)
                || server.config.host.localizedStandardContains(query)
                || server.config.displayGroup.localizedStandardContains(query)
                || (server.staticInfo?.hostname.localizedStandardContains(query) ?? false)
        }
    }

    private let gridColumns: [GridItem] = [
        GridItem(.adaptive(minimum: 310, maximum: 460), spacing: 14, alignment: .top)
    ]

    var body: some View {
        Group {
            if store.servers.isEmpty {
                emptyStateView
            } else {
                VStack(spacing: 0) {
                    summaryBar
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    cardGridContent
                }
            }
        }
        .background(LiquidGlassCanvasBackground())
        .navigationTitle("全部概览")
        .alert(
            "删除服务器",
            isPresented: Binding(
                get: { serverPendingDelete != nil },
                set: { if !$0 { serverPendingDelete = nil } }
            ),
            presenting: serverPendingDelete
        ) { config in
            Button("取消", role: .cancel) {
                serverPendingDelete = nil
            }
            Button("删除", role: .destructive) {
                store.deleteServer(id: config.id)
                serverPendingDelete = nil
            }
        } message: { config in
            Text("确定要删除「\(config.name)」吗？关联的钥匙串密码也将一并移除。")
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 22) {
            ZStack {
                Color.clear
                    .frame(width: 84, height: 84)
                    .liquidGlassCard(cornerRadius: 24, tint: Color.accentColor.opacity(0.12))
                Image(systemName: "server.rack")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.tint)
            }

            VStack(spacing: 8) {
                Text("暂无受监控的服务器")
                    .font(.title2.weight(.semibold))
                Text("通过无代理 SSH 连接，实时查看远端 Debian / Ubuntu 服务器的 CPU、内存、网络吞吐、磁盘与线程运行状态。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            LiquidGlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        store.isShowingAddServer = true
                    } label: {
                        Label("添加服务器", systemImage: "plus")
                    }
                    .liquidGlassButton(prominent: true)
                    .controlSize(.large)

                    Button {
                        store.isShowingSSHImport = true
                    } label: {
                        Label("从 ~/.ssh/config 导入", systemImage: "square.and.arrow.down")
                    }
                    .liquidGlassButton()
                    .controlSize(.large)

                    Button {
                        store.setDemoMode(true)
                    } label: {
                        Label("加载演示数据预览", systemImage: "sparkles")
                    }
                    .liquidGlassButton()
                    .controlSize(.large)
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top Summary Bar

    private var summaryBar: some View {
        Group {
            if isCompactSummaryBar {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        summaryMetricsStrip
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 10) {
                        summaryFilterPicker
                        summarySearchField(width: nil)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    summaryMetricsStrip
                    Spacer(minLength: 8)
                    summaryFilterPicker
                    summarySearchField(width: 175)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: 16)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 670
        } action: { compact in
            if compact != isCompactSummaryBar {
                isCompactSummaryBar = compact
            }
        }
    }

    private var summaryMetricsStrip: some View {
        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                summaryMetricPill(
                    title: "全部主机",
                    value: store.servers.count,
                    dotColor: .accentColor
                )
                summaryMetricPill(
                    title: "在线",
                    value: store.onlineCount,
                    dotColor: .green
                )
                summaryMetricPill(
                    title: "离线 / 重连",
                    value: store.offlineCount + store.reconnectingCount,
                    dotColor: (store.offlineCount + store.reconnectingCount) > 0 ? .orange : .secondary
                )
            }
        }
    }

    private var summaryFilterPicker: some View {
        Picker("状态筛选", selection: $filterStatus) {
            ForEach(StatusFilter.allCases) { option in
                Text(option.rawValue).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(minWidth: 185, maxWidth: 230)
        .pointingHandCursor()
    }

    private func summarySearchField(width: CGFloat?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.caption)
            TextField("筛选卡片…", text: $quickSearchText)
                .textFieldStyle(.plain)
                .textContentType(nil)
                .autocorrectionDisabled(true)
                .font(.callout)
            if !quickSearchText.isEmpty {
                Button {
                    quickSearchText = ""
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

    // MARK: - Grid

    @ViewBuilder
    private var cardGridContent: some View {
        if filteredLocalHost == nil && filteredServers.isEmpty {
            ContentUnavailableView {
                Label("无匹配的服务器", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("当前筛选条件下没有可显示的服务器卡片。")
            } actions: {
                Button("重置筛选") {
                    filterStatus = .all
                    quickSearchText = ""
                }
                .liquidGlassButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Isolated Fixed #1 Local Mac Host Spotlight (immutable, non-draggable, visually distinct)
                    if let local = filteredLocalHost {
                        LocalHostOverviewBanner(
                            server: local,
                            settings: store.settings,
                            isPinned: store.isServerPinned(local.id),
                            onSelect: {
                                store.selectSidebarItem(.server(local.id))
                            },
                            onTogglePin: {
                                store.togglePinServer(id: local.id)
                            }
                        )
                        .contextMenu {
                            ServerContextMenuContent(
                                server: local,
                                store: store,
                                onRequestDelete: { _ in }
                            )
                        }

                        if !filteredServers.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "server.rack")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text("远程服务器（\(filteredServers.count)）")
                                    .font(AppTypography.subsectionTitle)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Rectangle()
                                    .fill(Color(nsColor: .separatorColor).opacity(0.45))
                                    .frame(height: 0.75)
                            }
                            .padding(.top, 2)
                        }
                    }

                    if !filteredServers.isEmpty {
                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(filteredServers) { server in
                                ServerOverviewCard(
                                    server: server,
                                    settings: store.settings,
                                    isPinned: store.isServerPinned(server.id),
                                    onSelect: {
                                        store.selectSidebarItem(.server(server.id))
                                    },
                                    onTogglePin: {
                                        store.togglePinServer(id: server.id)
                                    },
                                    onRetry: {
                                        store.reconnectServer(id: server.id)
                                    },
                                    onVerifyHostKey: { challenge in
                                        store.pendingHostKeyChallenge = challenge
                                    }
                                )
                                .opacity(draggingServerID == server.id ? 0.55 : 1.0)
                                .onDrag {
                                    draggingServerID = server.id
                                    return NSItemProvider(object: server.id.uuidString as NSString)
                                }
                                .onDrop(
                                    of: [UTType.plainText],
                                    delegate: ServerCardDropDelegate(
                                        targetID: server.id,
                                        draggingServerID: $draggingServerID,
                                        onReorder: { draggedID, targetID in
                                            withAnimation(.snappy(duration: 0.22)) {
                                                store.reorderServer(draggedID: draggedID, toPositionOf: targetID)
                                            }
                                        }
                                    )
                                )
                                .contextMenu {
                                    ServerContextMenuContent(server: server, store: store) { config in
                                        serverPendingDelete = config
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }
}

// MARK: - Server Overview Card

private struct ServerOverviewCard: View {
    let server: ServerRuntimeState
    let settings: AppSettings
    let isPinned: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onRetry: () -> Void
    let onVerifyHostKey: (HostKeyChallenge) -> Void

    @State private var isHovering: Bool = false

    private var isLive: Bool {
        server.connectionState.isConnected && server.latestSnapshot != nil
    }

    private var sparklinePoints: [TimeSeriesPoint] {
        server.history.suffix(48)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            metricsSection
            if !server.connectionState.isConnected {
                offlineStatusBanner
            }
            footerSection
        }
        .padding(13)
        .liquidGlassCard(
            cornerRadius: 18,
            tint: nil,
            interactive: false
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    isHovering ? Color.accentColor.opacity(0.42) : Color.clear,
                    lineWidth: 1.25
                )
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .pointingHandCursor()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .onTapGesture {
            onSelect()
        }
    }

    // MARK: - Card Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                ConnectionStatusDot(state: server.connectionState, size: 8)

                Text(server.config.name)
                    .font(AppTypography.cardHostTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(server.config.displayGroup)
                    .font(AppTypography.microBadge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.75), in: Capsule())
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    onTogglePin()
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.caption2)
                        .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                        .padding(4)
                        .background(
                            Circle()
                                .fill(isPinned ? Color.accentColor.opacity(0.14) : Color.primary.opacity(isHovering ? 0.06 : 0))
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .opacity(isPinned || isHovering ? 1 : 0.45)
                .help(isPinned ? "取消菜单栏置顶" : "置顶到菜单栏（仅可置顶 1 台）")

                statusBadge
            }

            if let os = server.staticInfo?.osDisplayString, !os.isEmpty {
                HStack(spacing: 6) {
                    Text(os)
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)

                    if let snapshot = server.latestSnapshot {
                        uptimeBadge(snapshot.uptimeSeconds)
                    }
                }

                HStack(spacing: 5) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Text(server.config.displayAddress)
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                HStack(spacing: 6) {
                    Text(server.config.displayAddress)
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    if let snapshot = server.latestSnapshot {
                        uptimeBadge(snapshot.uptimeSeconds)
                    }
                }
            }
        }
    }

    private func uptimeBadge(_ uptimeSeconds: Double) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "clock")
                .font(.caption)
            Text(MetricFormatters.formatUptime(uptimeSeconds))
                .monospacedDigit()
        }
        .font(AppTypography.codeMeta)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var statusBadge: some View {
        Text(server.connectionState.shortBadgeLabel)
            .font(AppTypography.microBadge.weight(.semibold).monospacedDigit())
            .foregroundStyle(server.connectionState.indicatorColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(server.connectionState.indicatorColor.opacity(0.14), in: Capsule())
    }

    // MARK: - Metrics Body

    private var metricsSection: some View {
        VStack(spacing: 12) {
            // CPU + Sparkline
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                    if let snapshot = server.latestSnapshot {
                        Text(MetricFormatters.formatPercent(snapshot.cpu.totalPercent, decimals: 1))
                            .font(AppTypography.kpiCard)
                            .monospacedDigit()
                            .foregroundStyle(usageTint(for: snapshot.cpu.totalPercent))
                    } else {
                        Text("--")
                            .font(AppTypography.kpiCard)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 102, alignment: .leading)

                cpuSparkline
                    .frame(height: 38)
            }

            // Memory Bar
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("内存")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let snapshot = server.latestSnapshot {
                        Text(
                            "\(MetricFormatters.formatBytes(snapshot.memory.usedBytes)) / \(MetricFormatters.formatBytes(snapshot.memory.totalBytes)) (\(MetricFormatters.formatPercent(snapshot.memory.usedPercent, decimals: 0)))"
                        )
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.primary)
                    } else {
                        Text("-- / --")
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.secondary)
                    }
                }

                let pct = (server.latestSnapshot?.memory.usedPercent ?? 0) / 100.0
                let fillColor = usageTint(for: server.latestSnapshot?.memory.usedPercent ?? 0)
                CapsuleProgressBar(ratio: pct, tint: fillColor, height: 6, useGradient: true)
            }
        }
        .opacity(isLive ? 1.0 : 0.48)
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var cpuSparkline: some View {
        if sparklinePoints.count >= 2 {
            let lineColor = usageTint(for: server.latestSnapshot?.cpu.totalPercent ?? 0)
            LightweightSparklineView(
                values: sparklinePoints.map(\.cpuTotal),
                maxValue: 100,
                color: lineColor
            )
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    Text(server.connectionState.isConnected ? "等待采样趋势…" : "暂无趋势数据")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
        }
    }

    // MARK: - Offline / Error Banner

    private var offlineStatusBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: bannerIcon)
                .font(.caption)
                .foregroundStyle(server.connectionState.indicatorColor)

            Text(bannerMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if case .awaitingHostKey(let challenge) = server.connectionState {
                Button("验证密钥") {
                    onVerifyHostKey(challenge)
                }
                .liquidGlassButton(prominent: true)
                .controlSize(.small)
            } else {
                Button("重试") {
                    onRetry()
                }
                .liquidGlassButton()
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(server.connectionState.indicatorColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var bannerIcon: String {
        switch server.connectionState {
        case .awaitingHostKey:
            return "lock.shield"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .connecting, .reconnecting:
            return "arrow.triangle.2.circlepath"
        case .disconnected, .connected:
            return "bolt.slash"
        }
    }

    private var bannerMessage: String {
        if let error = server.connectionState.errorDetail, !error.isEmpty {
            return error
        }
        return server.connectionState.statusLabel
    }

    // MARK: - Footer Strip

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let snapshot = server.latestSnapshot {
                let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
                let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)

                // Row 1: Network RX / TX (fixed min-width + monospacedDigit avoids SwiftUI HStack relayout on every tick)
                HStack(spacing: 10) {
                    Label(
                        MetricFormatters.formatSpeed(rx, unit: settings.speedUnit),
                        systemImage: "arrow.down"
                    )
                    .foregroundStyle(.blue)
                    .monospacedDigit()
                    .frame(minWidth: 92, alignment: .leading)

                    Label(
                        MetricFormatters.formatSpeed(tx, unit: settings.speedUnit),
                        systemImage: "arrow.up"
                    )
                    .foregroundStyle(.green)
                    .monospacedDigit()
                    .frame(minWidth: 92, alignment: .leading)

                    Spacer(minLength: 0)
                }
                .font(AppTypography.codeMeta)
                .lineLimit(1)

                // Row 2: Thermal / GPU / Containers / Threads badges
                // Single-pass HStack eliminates two-pass MetadataFlowLayout sizeThatFits overhead on every tick.
                HStack(spacing: 5) {
                    if let temp = snapshot.thermal.primaryCelsius {
                        footerMetaPill(
                            icon: "thermometer.medium",
                            iconColor: MetricPalette.temperatureColor(temp),
                            text: MetricFormatters.formatTemperature(temp)
                        )
                        .help(
                            snapshot.thermal.sensors.isEmpty
                                ? "\(snapshot.thermal.primaryLabel) 温度 \(MetricFormatters.formatTemperature(temp, decimals: 1))"
                                : snapshot.thermal.sensors.map { "\($0.name) \(MetricFormatters.formatTemperature($0.celsius, decimals: 1))" }.joined(separator: " · ")
                        )
                    }

                    if snapshot.gpus.hasGPU, let gpuPct = snapshot.gpus.maxUtilizationPercent {
                        footerMetaPill(
                            icon: "display",
                            iconColor: gpuPct >= 80 ? .orange : .teal,
                            text: "GPU \(MetricFormatters.formatPercent(gpuPct, decimals: 0))"
                        )
                        .help(snapshot.gpus.devices.map(\.name).joined(separator: ", "))
                    }

                    if snapshot.containers.availability == .ok && snapshot.containers.totalCount > 0 {
                        footerMetaPill(
                            icon: "shippingbox",
                            iconColor: snapshot.containers.abnormalCount > 0 ? .orange : .secondary,
                            text: "容器 \(snapshot.containers.runningCount)/\(snapshot.containers.totalCount)"
                        )
                        .help("容器运行 \(snapshot.containers.runningCount) / 共 \(snapshot.containers.totalCount)")
                    }

                    footerMetaPill(
                        icon: "cpu",
                        iconColor: .secondary,
                        text: "线程 \(MetricFormatters.formatCount(snapshot.processSummary.totalThreads))"
                    )

                    Spacer(minLength: 0)
                }
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack {
                    Text("↓ --  ↑ --")
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("线程 --")
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .opacity(isLive ? 1.0 : 0.6)
        .padding(.top, 2)
        .transaction { $0.animation = nil }
    }

    private func footerMetaPill(icon: String, iconColor: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(iconColor)
            Text(text)
                .font(AppTypography.codeMeta)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.045), in: Capsule())
    }

    private func usageTint(for percent: Double) -> Color {
        MetricPalette.usageColor(percent, warning: 65, critical: 85, normal: .accentColor)
    }
}

// MARK: - Isolated Local Mac Host Spotlight Banner (Overview #1 Fixed Position)

private struct LocalHostOverviewBanner: View {
    let server: ServerRuntimeState
    let settings: AppSettings
    let isPinned: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    @State private var isHovering: Bool = false
    @State private var isCompactBanner: Bool = false

    private var accentGradient: LinearGradient {
        LinearGradient(
            colors: [Color.indigo, Color.teal],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accentGradient)
                        .frame(width: 36, height: 36)
                        .shadow(color: Color.indigo.opacity(0.24), radius: 5, x: 0, y: 2)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 7) {
                        Text(server.config.name)
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text("本机")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2)
                            .background(accentGradient, in: Capsule())

                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.teal)
                                .frame(width: 6, height: 6)
                            Text("本地直采 · 免 SSH")
                                .font(AppTypography.microBadge.weight(.semibold))
                                .foregroundStyle(Color.teal)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2)
                        .background(Color.teal.opacity(0.12), in: Capsule())
                    }

                    if let info = server.staticInfo {
                        Text("\(info.osDisplayString) · \(info.cpuModel) (\(info.coreSummary))")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("正在采集本机系统信息…")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if let snapshot = server.latestSnapshot {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.caption)
                        Text(MetricFormatters.formatUptime(snapshot.uptimeSeconds))
                            .monospacedDigit()
                    }
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }

                Button {
                    onTogglePin()
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.caption)
                        .foregroundStyle(isPinned ? Color.indigo : Color.secondary)
                        .padding(5)
                        .background(
                            Circle()
                                .fill(isPinned ? Color.indigo.opacity(0.14) : Color.primary.opacity(isHovering ? 0.06 : 0))
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help(isPinned ? "取消菜单栏置顶" : "将本机置顶到顶部菜单栏")

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isHovering ? Color.indigo : Color.secondary.opacity(0.6))
            }

            if let snapshot = server.latestSnapshot {
                if isCompactBanner {
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            cpuTile(snapshot)
                            memoryTile(snapshot)
                        }
                        HStack(spacing: 10) {
                            if snapshot.gpus.hasGPU {
                                gpuTile(snapshot)
                            }
                            networkDiskTile(snapshot)
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        cpuTile(snapshot)
                        memoryTile(snapshot)
                        if snapshot.gpus.hasGPU {
                            gpuTile(snapshot)
                        }
                        networkDiskTile(snapshot)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.indigo.opacity(isHovering ? 0.11 : 0.075),
                            Color.teal.opacity(isHovering ? 0.085 : 0.055)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .allowsHitTesting(false)
        }
        .liquidGlassCard(cornerRadius: 16, tint: Color.indigo.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.indigo.opacity(isHovering ? 0.65 : 0.42),
                            Color.teal.opacity(isHovering ? 0.55 : 0.34)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isHovering ? 1.5 : 1.15
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: Color.indigo.opacity(isHovering ? 0.14 : 0.07),
            radius: isHovering ? 14 : 8,
            x: 0,
            y: isHovering ? 6 : 3
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .pointingHandCursor()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 680
        } action: { compact in
            if compact != isCompactBanner {
                isCompactBanner = compact
            }
        }
        .onTapGesture {
            onSelect()
        }
    }

    private func cpuTile(_ snapshot: MetricSnapshot) -> some View {
        let cpuColor = MetricPalette.usageColor(snapshot.cpu.totalPercent, warning: 70, critical: 85, normal: .indigo)
        let sparkPoints = server.history.suffix(36).map(\.cpuTotal)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("CPU")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(MetricFormatters.formatPercent(snapshot.cpu.totalPercent))
                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(cpuColor)
            }
            if sparkPoints.count >= 2 {
                LightweightSparklineView(values: sparkPoints, maxValue: 100, color: cpuColor)
                    .frame(height: 22)
            } else {
                CapsuleProgressBar(ratio: snapshot.cpu.totalPercent / 100.0, tint: cpuColor, height: 5.5)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func memoryTile(_ snapshot: MetricSnapshot) -> some View {
        let memColor = MetricPalette.usageColor(snapshot.memory.usedPercent, warning: 75, critical: 90, normal: .blue)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("内存")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(MetricFormatters.formatPercent(snapshot.memory.usedPercent, decimals: 0))
                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(memColor)
            }
            CapsuleProgressBar(ratio: snapshot.memory.usedPercent / 100.0, tint: memColor, height: 5.5)
            Text("\(formatBytes(snapshot.memory.usedBytes)) / \(formatBytes(snapshot.memory.totalBytes))")
                .font(AppTypography.codeMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func gpuTile(_ snapshot: MetricSnapshot) -> some View {
        let gpuPct = snapshot.gpus.maxUtilizationPercent ?? 0
        let gpuColor = MetricPalette.usageColor(gpuPct, warning: 70, critical: 88, normal: .teal)
        let gpuName = snapshot.gpus.devices.first?.name ?? "GPU"
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("GPU")
                    .font(AppTypography.microBadge.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(MetricFormatters.formatPercent(gpuPct, decimals: 0))
                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(gpuColor)
            }
            CapsuleProgressBar(ratio: gpuPct / 100.0, tint: gpuColor, height: 5.5, useGradient: true)
            Text(gpuName)
                .font(AppTypography.codeMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func networkDiskTile(_ snapshot: MetricSnapshot) -> some View {
        let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
        let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
        let rootDisk = snapshot.diskMounts.first(where: { $0.mountPoint == "/" })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("↓ \(MetricFormatters.formatSpeed(rx, unit: settings.speedUnit))")
                    .foregroundStyle(.blue)
                Text("↑ \(MetricFormatters.formatSpeed(tx, unit: settings.speedUnit))")
                    .foregroundStyle(.green)
            }
            .font(AppTypography.codeMeta)
            .monospacedDigit()
            .lineLimit(1)

            HStack(spacing: 8) {
                if let disk = rootDisk {
                    Text("磁盘 \(MetricFormatters.formatPercent(disk.usedPercent, decimals: 0))")
                        .foregroundStyle(.secondary)
                }
                Text("进程 \(MetricFormatters.formatCount(snapshot.processSummary.totalProcesses))")
                    .foregroundStyle(.secondary)
                if let temp = snapshot.thermal.primaryCelsius {
                    HStack(spacing: 2) {
                        Image(systemName: "thermometer.medium")
                            .font(.system(size: 10))
                        Text(MetricFormatters.formatTemperature(temp))
                    }
                    .foregroundStyle(MetricPalette.temperatureColor(temp))
                }
            }
            .font(AppTypography.microBadge)
            .monospacedDigit()
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ServerCardDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingServerID: UUID?
    let onReorder: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedID = draggingServerID, draggedID != targetID else { return }
        onReorder(draggedID, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingServerID = nil
        return true
    }

    func dropExited(info: DropInfo) {
        // Keep draggingServerID until drop completes or drag ends
    }
}

#Preview("概览卡片墙") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.overview")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    return OverviewWallView(store: store)
        .frame(width: 960, height: 680)
}

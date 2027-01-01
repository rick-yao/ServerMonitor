import SwiftUI

/// High-density single-screen cockpit dashboard for a single remote Linux server.
///
/// Adapts smoothly across window widths:
/// - Wide / Full-screen (`>= 1080pt`): Compact header strip + 3-column Bento Row 1 (CPU / Memory / Network)
///   + 2-column Bento Row 2 (Disk 42% / Processes & Threads 58%) — fits on one full screen with zero vertical scroll.
/// - Medium (`780..<1080pt`): 2-column grid.
/// - Narrow (`< 780pt`): Single-column scrollable stack.
struct ServerDetailView: View {
    private enum DetailLayoutMode: Equatable {
        case wideThreeCol
        case mediumTwoCol
        case narrowOneCol
    }

    let runtime: ServerRuntimeState
    let store: MonitorStore

    @State private var layoutMode: DetailLayoutMode = .wideThreeCol
    @State private var isLiveResizing: Bool = false

    init(runtime: ServerRuntimeState, store: MonitorStore) {
        self.runtime = runtime
        self.store = store
    }

    private var isWideThreeColumn: Bool {
        layoutMode == .wideThreeCol
    }

    private var isTwoColumnLayout: Bool {
        layoutMode == .mediumTwoCol
    }

    private var isConnectionDegraded: Bool {
        !runtime.connectionState.isConnected
    }

    private var selectedTimeRange: ChartTimeRange {
        store.settings.chartTimeRange
    }

    private var referenceDate: Date {
        runtime.lastUpdated ?? runtime.history.last?.timestamp ?? Date()
    }

    private var historyWindow: [TimeSeriesPoint] {
        runtime.history.suffix(for: selectedTimeRange, relativeTo: referenceDate)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if isConnectionDegraded {
                    ConnectionStatusBanner(runtime: runtime, store: store)
                }

                BasicInfoHeaderView(runtime: runtime, store: store)

                if let snapshot = runtime.latestSnapshot {
                    dashboardContent(for: snapshot)
                        .opacity(isConnectionDegraded ? 0.62 : 1.0)
                        .animation(.easeInOut(duration: 0.2), value: isConnectionDegraded)
                } else {
                    emptySnapshotPlaceholder
                }
            }
            .padding(12)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.isWindowLiveResizing, isLiveResizing)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .background(LiquidGlassCanvasBackground())
        .navigationTitle(runtime.config.name)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { _ in
            if !isLiveResizing { isLiveResizing = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { _ in
            if isLiveResizing { isLiveResizing = false }
        }
        .onGeometryChange(for: DetailLayoutMode.self) { proxy in
            let w = proxy.size.width
            if w >= 1140 { return .wideThreeCol }
            if w >= 820 { return .mediumTwoCol }
            return .narrowOneCol
        } action: { newMode in
            if newMode != layoutMode {
                layoutMode = newMode
            }
        }
        .onAppear {
            store.syncDetailVisibility()
        }
        .onChange(of: runtime.id) { _, _ in
            store.syncDetailVisibility()
        }
        .onDisappear {
            store.syncDetailVisibility()
        }
    }

    @ViewBuilder
    private func dashboardContent(for snapshot: MetricSnapshot) -> some View {
        let window = historyWindow
        let refDate = referenceDate
        let range = selectedTimeRange

        if isWideThreeColumn {
            // Row 1: 3-column equal-width & equal-height Bento (single-pass EqualHeightRowLayout, zero fixedSize double-pass)
            EqualHeightRowLayout(spacing: 10, weights: [1, 1, 1]) {
                CpuModuleView(
                    cpu: snapshot.cpu,
                    staticInfo: runtime.staticInfo,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate,
                    thermal: snapshot.thermal,
                    isCompactColumn: true
                )

                MemoryModuleView(
                    memory: snapshot.memory,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate
                )

                NetworkModuleView(
                    serverID: runtime.id,
                    network: snapshot.network,
                    history: window,
                    timeRange: range,
                    speedUnit: store.settings.speedUnit,
                    defaultShowVirtual: store.settings.showVirtualNetworkInterfaces,
                    referenceDate: refDate,
                    isCompactColumn: true
                )
            }
            .environment(\.detailCardFillHeight, true)

            // Row 2: 2-column equal-height asymmetric Bento (Disk 39% | Processes & Threads 61%)
            EqualHeightRowLayout(spacing: 10, weights: [0.39, 0.61]) {
                DiskModuleView(
                    mounts: snapshot.diskMounts,
                    diskIO: snapshot.diskIO,
                    history: window,
                    timeRange: range,
                    defaultShowAllMounts: store.settings.showAllDiskMounts,
                    referenceDate: refDate,
                    thermal: snapshot.thermal,
                    isWideLayout: false
                )

                ProcessThreadModuleView(
                    summary: snapshot.processSummary,
                    processes: snapshot.topProcesses
                )
            }
            .environment(\.detailCardFillHeight, true)
        } else if isTwoColumnLayout {
            CpuModuleView(
                cpu: snapshot.cpu,
                staticInfo: runtime.staticInfo,
                history: window,
                timeRange: range,
                referenceDate: refDate,
                thermal: snapshot.thermal,
                isCompactColumn: false
            )

            EqualHeightRowLayout(spacing: 10, weights: [1, 1]) {
                MemoryModuleView(
                    memory: snapshot.memory,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate
                )

                NetworkModuleView(
                    serverID: runtime.id,
                    network: snapshot.network,
                    history: window,
                    timeRange: range,
                    speedUnit: store.settings.speedUnit,
                    defaultShowVirtual: store.settings.showVirtualNetworkInterfaces,
                    referenceDate: refDate,
                    isCompactColumn: true
                )
            }
            .environment(\.detailCardFillHeight, true)

            EqualHeightRowLayout(spacing: 10, weights: [1, 1]) {
                DiskModuleView(
                    mounts: snapshot.diskMounts,
                    diskIO: snapshot.diskIO,
                    history: window,
                    timeRange: range,
                    defaultShowAllMounts: store.settings.showAllDiskMounts,
                    referenceDate: refDate,
                    thermal: snapshot.thermal,
                    isWideLayout: false
                )

                ProcessThreadModuleView(
                    summary: snapshot.processSummary,
                    processes: snapshot.topProcesses
                )
            }
            .environment(\.detailCardFillHeight, true)
        } else {
            CpuModuleView(
                cpu: snapshot.cpu,
                staticInfo: runtime.staticInfo,
                history: window,
                timeRange: range,
                referenceDate: refDate,
                thermal: snapshot.thermal,
                isCompactColumn: false
            )

            MemoryModuleView(
                memory: snapshot.memory,
                history: window,
                timeRange: range,
                referenceDate: refDate
            )

            NetworkModuleView(
                serverID: runtime.id,
                network: snapshot.network,
                history: window,
                timeRange: range,
                speedUnit: store.settings.speedUnit,
                defaultShowVirtual: store.settings.showVirtualNetworkInterfaces,
                referenceDate: refDate,
                isCompactColumn: false
            )

            DiskModuleView(
                mounts: snapshot.diskMounts,
                diskIO: snapshot.diskIO,
                history: window,
                timeRange: range,
                defaultShowAllMounts: store.settings.showAllDiskMounts,
                referenceDate: refDate,
                thermal: snapshot.thermal,
                isWideLayout: false
            )

            ProcessThreadModuleView(
                summary: snapshot.processSummary,
                processes: snapshot.topProcesses
            )
        }

        // Kept outside the layout-mode branch so resizing across 820pt/1140pt preserves module @State!
        if snapshot.thermal.hasTemperature {
            ThermalModuleView(thermal: snapshot.thermal)
        }

        if snapshot.gpus.hasGPU {
            GPUModuleView(
                summary: snapshot.gpus,
                history: window,
                timeRange: range,
                referenceDate: refDate
            )
        }

        if snapshot.containers.hasRuntime {
            ContainerModuleView(summary: snapshot.containers)
        }
    }

    private var emptySnapshotPlaceholder: some View {
        DetailCardContainer {
            VStack(spacing: 10) {
                switch runtime.connectionState {
                case .connecting:
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在采集远程主机首帧监控数据…")
                        .font(.headline)
                    Text("通过 SSH 连接至 \(runtime.config.displayAddress)，无需在服务器安装 Agent。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                case .reconnecting(let attempt, let nextRetrySeconds, let lastError):
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text("暂无可用监控快照（第 \(attempt) 次重连，\(nextRetrySeconds) 秒后重试）")
                        .font(.headline)
                        .monospacedDigit()
                    if !lastError.isEmpty {
                        Text(lastError)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                    }
                    Button {
                        store.reconnectServer(id: runtime.id)
                    } label: {
                        Label("立即重连", systemImage: "arrow.clockwise")
                    }
                    .liquidGlassButton(prominent: true)

                case .awaitingHostKey(let challenge):
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 30))
                        .foregroundStyle(.yellow)
                    Text("等待验证远程主机指纹")
                        .font(.headline)
                    Text("主机 \(challenge.host):\(challenge.port) 尚未记录在 ~/.ssh/known_hosts 中，请确认指纹后继续采集。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                    Button {
                        store.pendingHostKeyChallenge = challenge
                    } label: {
                        Label("验证指纹", systemImage: "checkmark.shield")
                    }
                    .liquidGlassButton(prominent: true)

                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.red)
                    Text("无法获取监控数据")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                    Button {
                        store.reconnectServer(id: runtime.id)
                    } label: {
                        Label("立即重连", systemImage: "arrow.clockwise")
                    }
                    .liquidGlassButton(prominent: true)

                case .disconnected:
                    Image(systemName: "bolt.slash")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("当前未连接此服务器")
                        .font(.headline)
                    Text("点击下方按钮建立 SSH 监控流以查看实时 CPU、内存、网络、磁盘及进程数据。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        store.connectServer(id: runtime.id)
                    } label: {
                        Label("立即连接", systemImage: "play.fill")
                    }
                    .liquidGlassButton(prominent: true)

                case .connected:
                    ProgressView()
                        .controlSize(.regular)
                    Text("已连接，正在等待首帧指标数据…")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        }
    }
}

// MARK: - Connection Status Banner

private struct ConnectionStatusBanner: View {
    let runtime: ServerRuntimeState
    let store: MonitorStore

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            leadingIcon

            VStack(alignment: .leading, spacing: 2) {
                Text(bannerTitle)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()

                if let subtitle = bannerSubtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 8)

            if runtime.latestSnapshot != nil {
                Text("下方保留最近快照")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .liquidGlassCapsule()
            }

            actionButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: 14, tint: bannerTint.opacity(0.18))
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch runtime.connectionState {
        case .connecting:
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        case .reconnecting:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        case .awaitingHostKey:
            Image(systemName: "exclamationmark.shield.fill")
                .font(.callout)
                .foregroundStyle(.yellow)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .font(.callout)
                .foregroundStyle(.red)
        case .disconnected:
            Image(systemName: "pause.circle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .connected:
            EmptyView()
        }
    }

    private var bannerTint: Color {
        switch runtime.connectionState {
        case .connecting, .reconnecting:
            return .orange
        case .awaitingHostKey:
            return .yellow
        case .failed:
            return .red
        case .disconnected:
            return .secondary
        case .connected:
            return .green
        }
    }

    private var bannerTitle: String {
        switch runtime.connectionState {
        case .connecting:
            return "正在连接 \(runtime.config.displayAddress)…"
        case .reconnecting(let attempt, let nextRetrySeconds, _):
            return "连接已断开，第 \(attempt) 次重连（\(nextRetrySeconds) 秒后重试）"
        case .awaitingHostKey(let challenge):
            return "需要验证主机密钥：\(challenge.host):\(challenge.port)（\(challenge.keyType)）"
        case .failed:
            return "SSH 连接失败"
        case .disconnected:
            return "监控会话已断开"
        case .connected:
            return "已连接"
        }
    }

    private var bannerSubtitle: String? {
        switch runtime.connectionState {
        case .reconnecting(_, _, let lastError):
            return lastError
        case .awaitingHostKey(let challenge):
            return "SHA-256 指纹：\(challenge.fingerprintSHA256)"
        case .failed(let message):
            return message
        case .disconnected:
            return "已停止拉取实时指标，可随时重新连接。"
        case .connecting, .connected:
            return nil
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch runtime.connectionState {
        case .awaitingHostKey(let challenge):
            Button {
                store.pendingHostKeyChallenge = challenge
            } label: {
                Label("验证指纹", systemImage: "checkmark.shield")
            }
            .liquidGlassButton(prominent: true)
            .tint(.orange)
            .controlSize(.small)

        case .disconnected:
            Button {
                store.connectServer(id: runtime.id)
            } label: {
                Label("立即连接", systemImage: "play.fill")
            }
            .liquidGlassButton(prominent: true)
            .controlSize(.small)

        case .reconnecting, .failed, .connecting:
            Button {
                store.reconnectServer(id: runtime.id)
            } label: {
                Label("立即重连", systemImage: "arrow.clockwise")
            }
            .liquidGlassButton()
            .controlSize(.small)

        case .connected:
            EmptyView()
        }
    }
}

// MARK: - Shared Detail Dashboard Components

private struct DetailCardFillHeightKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct IsWindowLiveResizingKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var detailCardFillHeight: Bool {
        get { self[DetailCardFillHeightKey.self] }
        set { self[DetailCardFillHeightKey.self] = newValue }
    }

    var isWindowLiveResizing: Bool {
        get { self[IsWindowLiveResizingKey.self] }
        set { self[IsWindowLiveResizingKey.self] = newValue }
    }
}

/// Single-pass weighted horizontal bento row layout that sizes every card to the tallest card
/// in the row without `.fixedSize(horizontal: false, vertical: true)` multi-pass recursion.
struct EqualHeightRowLayout: Layout {
    var spacing: CGFloat = 10
    var weights: [CGFloat]

    struct Cache {
        var lastWidth: CGFloat = -1
        var colWidths: [CGFloat] = []
        var rowHeight: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.lastWidth = -1
    }

    private func computeMetrics(totalWidth: CGFloat, subviews: Subviews, cache: inout Cache) -> ([CGFloat], CGFloat) {
        let count = subviews.count
        guard count > 0 else { return ([], 0) }
        if abs(cache.lastWidth - totalWidth) < 0.5, cache.colWidths.count == count {
            return (cache.colWidths, cache.rowHeight)
        }

        let totalSpacing = spacing * CGFloat(max(0, count - 1))
        let availableWidth = max(0, totalWidth - totalSpacing)
        let effectiveWeights: [CGFloat] = (0..<count).map { idx in
            idx < weights.count ? max(0.01, weights[idx]) : 1.0
        }
        let weightSum = effectiveWeights.reduce(0, +)

        var colWidths: [CGFloat] = []
        colWidths.reserveCapacity(count)
        var maxH: CGFloat = 0

        for i in 0..<count {
            let w = (availableWidth * (effectiveWeights[i] / weightSum)).rounded(.down)
            colWidths.append(w)
            let measured = subviews[i].sizeThatFits(ProposedViewSize(width: w, height: nil))
            if measured.height > maxH {
                maxH = measured.height
            }
        }

        cache.lastWidth = totalWidth
        cache.colWidths = colWidths
        cache.rowHeight = maxH
        return (colWidths, maxH)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 900
        let (_, maxH) = computeMetrics(totalWidth: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: maxH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let (colWidths, maxH) = computeMetrics(totalWidth: bounds.width, subviews: subviews, cache: &cache)
        var x = bounds.minX
        for i in 0..<subviews.count {
            let w = colWidths[i]
            subviews[i].place(
                at: CGPoint(x: x, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: w, height: maxH)
            )
            x += w + spacing
        }
    }
}

struct DetailCardContainer<Content: View>: View {
    @Environment(\.detailCardFillHeight) private var fillHeight
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(
                minWidth: 0,
                maxWidth: .infinity,
                maxHeight: fillHeight ? .infinity : nil,
                alignment: .topLeading
            )
            .liquidGlassCard(cornerRadius: 16)
    }
}

struct DetailSectionHeader<Trailing: View>: View {
    let title: String
    let systemImage: String
    private let trailing: Trailing

    init(
        title: String,
        systemImage: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(title)
                    .font(AppTypography.sectionTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)
                trailing
            }

            Divider()
                .opacity(0.45)
        }
    }
}

struct DetailChartEmptyPlaceholder: View {
    let message: String

    init(message: String = "正在积累趋势数据…") {
        self.message = message
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "chart.xyaxis.line")
                .font(.callout)
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

enum DetailDashboardHelpers {
    /// Finds the `TimeSeriesPoint` closest to `target` using binary search on monotonic timestamps.
    static func nearestPoint(in points: [TimeSeriesPoint], to target: Date?) -> TimeSeriesPoint? {
        guard let target, !points.isEmpty else { return nil }
        var low = 0
        var high = points.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].timestamp < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return points[0] }
        let current = points[low]
        let previous = points[low - 1]
        let diffCurrent = abs(current.timestamp.timeIntervalSince(target))
        let diffPrevious = abs(previous.timestamp.timeIntervalSince(target))
        return diffPrevious <= diffCurrent ? previous : current
    }

    static func chartXDomain(referenceDate: Date, range: ChartTimeRange) -> ClosedRange<Date> {
        let start = referenceDate.addingTimeInterval(-range.seconds)
        return start...referenceDate
    }

    static func formatChartTime(_ date: Date, range: ChartTimeRange) -> String {
        switch range {
        case .oneMinute:
            return formatLocalClock(date, includeSeconds: true)
        case .fiveMinutes, .fifteenMinutes:
            return formatLocalClock(date, includeSeconds: false)
        }
    }

    static func formatPreciseTime(_ date: Date) -> String {
        formatLocalClock(date, includeSeconds: true)
    }

    /// Zero-Locale fast `HH:mm` / `HH:mm:ss` formatter using `localtime_r` into a stack buffer.
    private static func formatLocalClock(_ date: Date, includeSeconds: Bool) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var tmVal = tm()
        localtime_r(&t, &tmVal)
        let h = Int(tmVal.tm_hour)
        let m = Int(tmVal.tm_min)
        let s = Int(tmVal.tm_sec)

        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            48 &+ UInt8((h / 10) % 10),
            48 &+ UInt8(h % 10),
            58,
            48 &+ UInt8((m / 10) % 10),
            48 &+ UInt8(m % 10),
            58,
            48 &+ UInt8((s / 10) % 10),
            48 &+ UInt8(s % 10)
        )
        let count = includeSeconds ? 8 : 5
        return withUnsafeBytes(of: &buf) { raw in
            String(decoding: raw.prefix(count), as: UTF8.self)
        }
    }

    static func statusColor(for state: ServerConnectionState) -> Color {
        switch state {
        case .connected:
            return .green
        case .connecting, .reconnecting:
            return .orange
        case .awaitingHostKey:
            return .yellow
        case .failed:
            return .red
        case .disconnected:
            return .secondary
        }
    }
}

#Preview("Debian 8核 · 宽屏一屏") {
    let store = MonitorStore(services: .stub)
    let states = PreviewFixtures.makeDemoRuntimeStates()
    ServerDetailView(runtime: states[0], store: store)
        .frame(width: 1280, height: 820)
}

#Preview("Ubuntu 32核 · 高负载") {
    let store = MonitorStore(services: .stub)
    let states = PreviewFixtures.makeDemoRuntimeStates()
    ServerDetailView(runtime: states[1], store: store)
        .frame(width: 1280, height: 820)
}

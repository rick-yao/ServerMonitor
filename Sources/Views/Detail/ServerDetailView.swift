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

    private var availableExtensionSlots: [MetricExtensionSlot] {
        runtime.extensionSlots.filter(\.isAvailable)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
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

                // V2 extension hook: renders nothing in V1 when no extension slot is available.
                if !availableExtensionSlots.isEmpty {
                    MetricExtensionSectionView(slots: availableExtensionSlots)
                }
            }
            .padding(12)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .background(LiquidGlassCanvasBackground())
        .navigationTitle(runtime.config.name)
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
            // Row 1: 3-column equal-width & equal-height Bento (CPU | Memory & Swap | Network)
            HStack(alignment: .top, spacing: 10) {
                CpuModuleView(
                    cpu: snapshot.cpu,
                    staticInfo: runtime.staticInfo,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate,
                    isCompactColumn: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                MemoryModuleView(
                    memory: snapshot.memory,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .environment(\.detailCardFillHeight, true)
            .fixedSize(horizontal: false, vertical: true)

            // Row 2: 2-column equal-height asymmetric Bento (Disk 41% | Processes & Threads 59%)
            HStack(alignment: .top, spacing: 10) {
                DiskModuleView(
                    mounts: snapshot.diskMounts,
                    diskIO: snapshot.diskIO,
                    history: window,
                    timeRange: range,
                    defaultShowAllMounts: store.settings.showAllDiskMounts,
                    referenceDate: refDate,
                    isWideLayout: false
                )
                .frame(minWidth: 340, maxWidth: 460, maxHeight: .infinity, alignment: .top)

                ProcessThreadModuleView(
                    summary: snapshot.processSummary,
                    processes: snapshot.topProcesses
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .environment(\.detailCardFillHeight, true)
            .fixedSize(horizontal: false, vertical: true)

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
        } else if isTwoColumnLayout {
            CpuModuleView(
                cpu: snapshot.cpu,
                staticInfo: runtime.staticInfo,
                history: window,
                timeRange: range,
                referenceDate: refDate,
                isCompactColumn: false
            )

            HStack(alignment: .top, spacing: 10) {
                MemoryModuleView(
                    memory: snapshot.memory,
                    history: window,
                    timeRange: range,
                    referenceDate: refDate
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .environment(\.detailCardFillHeight, true)
            .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                DiskModuleView(
                    mounts: snapshot.diskMounts,
                    diskIO: snapshot.diskIO,
                    history: window,
                    timeRange: range,
                    defaultShowAllMounts: store.settings.showAllDiskMounts,
                    referenceDate: refDate,
                    isWideLayout: false
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                ProcessThreadModuleView(
                    summary: snapshot.processSummary,
                    processes: snapshot.topProcesses
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .environment(\.detailCardFillHeight, true)
            .fixedSize(horizontal: false, vertical: true)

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
        } else {
            CpuModuleView(
                cpu: snapshot.cpu,
                staticInfo: runtime.staticInfo,
                history: window,
                timeRange: range,
                referenceDate: refDate,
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
                isWideLayout: false
            )

            ProcessThreadModuleView(
                summary: snapshot.processSummary,
                processes: snapshot.topProcesses
            )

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

// MARK: - V2 Extension Hook

private struct MetricExtensionSectionView: View {
    let slots: [MetricExtensionSlot]

    var body: some View {
        ForEach(slots) { slot in
            switch slot.kind {
            case .gpu:
                DetailCardContainer {
                    DetailSectionHeader(title: slot.displayTitle, systemImage: "cpu.fill")
                }
            }
        }
    }
}

// MARK: - Shared Detail Dashboard Components

private struct DetailCardFillHeightKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var detailCardFillHeight: Bool {
        get { self[DetailCardFillHeightKey.self] }
        set { self[DetailCardFillHeightKey.self] = newValue }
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

struct DetailLegendDot: View {
    let color: Color
    let label: String
    let value: String?

    init(color: Color, label: String, value: String? = nil) {
        self.color = color
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let value {
                Text(value)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.045), in: Capsule())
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

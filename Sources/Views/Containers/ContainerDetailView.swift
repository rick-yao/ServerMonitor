import AppKit
import ServerMonitorCore
import SwiftUI

/// Detailed container inspector & real-time log viewer for macOS.
///
/// Performance guarantees:
/// - Reads ONLY `server.latestContainers` (never `latestSnapshot`) -> ZERO invalidations on 1s/2s CPU/network ticks.
/// - Strict "not visible = no render & no request":
///   - `ContainerOverviewPaneView` and `ContainerLogsPaneView` are isolated subviews; only the active pane is mounted.
///   - Switching away from Live Logs immediately unmounts `ContainerLogsPaneView`, cancels the SSH stream/process,
///     and frees the log buffer without touching parent state.
///   - Event-driven 60ms log coalescing (ZERO idle polling timers).
struct ContainerDetailView: View {
    private enum DetailSegment: String, CaseIterable, Identifiable {
        case overview = "详细信息"
        case logs = "实时日志"
        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .overview: return "info.circle"
            case .logs: return "terminal"
            }
        }
    }

    private struct PendingConfirmation: Identifiable {
        let id = UUID()
        let action: ContainerAction
    }

    let store: MonitorStore
    let server: ServerRuntimeState
    let containerId: String
    let initialSnapshot: ContainerEntry?
    let onBack: () -> Void

    @State private var selectedSegment: DetailSegment = .overview
    @State private var inspectInfo: ContainerInspectInfo?
    @State private var isLoadingInspect: Bool = false
    @State private var inspectError: String?
    @State private var inspectRefreshToken: UInt64 = 0
    @State private var actionFeedbackError: String?
    @State private var pendingConfirmation: PendingConfirmation?

    private var liveEntry: ContainerEntry? {
        server.latestContainers.containers.first(where: { $0.id == containerId })
            ?? initialSnapshot
    }

    private var runtimeKind: ContainerRuntimeKind {
        inspectInfo?.runtime
            ?? server.latestContainers.runtime
            ?? server.staticInfo?.containerRuntime
            ?? .docker
    }

    private var inFlightAction: ContainerAction? {
        store.containerInFlightAction(serverId: server.id, containerId: containerId)
    }

    private var effectiveState: ContainerState {
        liveEntry?.state ?? inspectInfo?.state ?? .unknown
    }

    private var displayName: String {
        liveEntry?.name ?? inspectInfo?.name ?? containerId
    }

    var body: some View {
        VStack(spacing: 10) {
            floatingHeaderCard
                .padding(.horizontal, 14)
                .padding(.top, 10)

            if let err = actionFeedbackError {
                inlineErrorBanner(err) { actionFeedbackError = nil }
                    .padding(.horizontal, 14)
            }

            if selectedSegment == .overview {
                ContainerOverviewPaneView(
                    liveEntry: liveEntry,
                    effectiveState: effectiveState,
                    runtimeKind: runtimeKind,
                    stateColor: stateColor,
                    inspectInfo: inspectInfo,
                    isLoadingInspect: isLoadingInspect,
                    inspectError: inspectError,
                    onRetryInspect: {
                        inspectRefreshToken &+= 1
                    }
                )
                .task(id: "\(containerId)-\(inspectRefreshToken)") {
                    await loadInspect(forceRefresh: inspectRefreshToken > 0)
                }
            } else {
                ContainerLogsPaneView(
                    store: store,
                    serverId: server.id,
                    containerId: containerId
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LiquidGlassCanvasBackground())
        .navigationTitle(displayName)
        .alert(
            pendingConfirmation?.action.confirmationTitle(containerName: displayName) ?? "",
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
                let action = item.action
                pendingConfirmation = nil
                triggerAction(action)
            }
        } message: { item in
            Text(item.action.confirmationMessage(containerName: displayName, serverName: server.config.name))
        }
    }

    // MARK: - Floating Liquid Glass Header

    private var floatingHeaderCard: some View {
        DetailCardContainer(padding: 11) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onBack) {
                    Label("返回", systemImage: "chevron.left")
                }
                .liquidGlassButton()
                .controlSize(.small)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(displayName)
                            .font(AppTypography.pageTitle)
                            .lineLimit(1)

                        Text(runtimeKind.displayName)
                            .font(AppTypography.microBadge)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())

                        Text(server.config.name)
                            .font(AppTypography.microBadge)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Circle()
                                .fill(stateColor)
                                .frame(width: 7, height: 7)
                            Text(liveEntry?.isUnhealthy == true ? "不健康" : effectiveState.label)
                                .font(AppTypography.pillValue)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .liquidGlassCapsule(tint: stateColor.opacity(0.16))
                    }

                    Text(liveEntry?.statusText ?? effectiveState.label)
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                LiquidGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(DetailSegment.allCases) { seg in
                            Button {
                                guard selectedSegment != seg else { return }
                                selectedSegment = seg
                            } label: {
                                Label(seg.rawValue, systemImage: seg.systemImage)
                            }
                            .liquidGlassButton(prominent: selectedSegment == seg)
                            .controlSize(.small)
                        }
                    }
                }

                actionButtonsGroup
            }
        }
    }

    private var actionButtonsGroup: some View {
        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if let active = inFlightAction {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.8)
                        Text(active.inProgressLabel)
                            .font(AppTypography.pillValue)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .liquidGlassCapsule(tint: Color.accentColor.opacity(0.12))
                } else {
                    if !effectiveState.isRunning {
                        Button {
                            requestAction(.start)
                        } label: {
                            Label("启动", systemImage: "play.fill")
                        }
                        .liquidGlassButton(prominent: true)
                        .tint(.green)
                        .controlSize(.small)
                        .disabled(!server.connectionState.isConnected)
                    } else {
                        Button {
                            requestAction(.restart)
                        } label: {
                            Label("重启", systemImage: "arrow.clockwise")
                        }
                        .liquidGlassButton()
                        .controlSize(.small)
                        .disabled(!server.connectionState.isConnected)

                        Button(role: .destructive) {
                            requestAction(.stop)
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                        }
                        .liquidGlassButton()
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(!server.connectionState.isConnected)
                    }
                }

                if selectedSegment == .overview {
                    Button {
                        inspectRefreshToken &+= 1
                    } label: {
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .disabled(isLoadingInspect)
                    .help("刷新容器详细信息")
                }
            }
        }
    }

    // MARK: - Actions & On-Demand Inspect

    private func loadInspect(forceRefresh: Bool) async {
        // Avoid redundant fetch when switching back from logs if already loaded and not forcing refresh
        if !forceRefresh, inspectInfo != nil {
            return
        }
        isLoadingInspect = true
        inspectError = nil
        do {
            let info = try await store.inspectContainer(
                containerId: containerId,
                on: server.id,
                forceRefresh: forceRefresh
            )
            if !Task.isCancelled {
                inspectInfo = info
            }
        } catch {
            if !Task.isCancelled {
                inspectError = error.localizedDescription
            }
        }
        isLoadingInspect = false
    }

    private func requestAction(_ action: ContainerAction) {
        if action.requiresConfirmation {
            pendingConfirmation = PendingConfirmation(action: action)
        } else {
            triggerAction(action)
        }
    }

    private func triggerAction(_ action: ContainerAction) {
        actionFeedbackError = nil
        Task {
            let result = await store.performContainerAction(action, containerId: containerId, on: server.id)
            switch result {
            case .success:
                if selectedSegment == .overview {
                    inspectRefreshToken &+= 1
                } else {
                    inspectInfo = nil
                }
            case .failure(let error):
                actionFeedbackError = "\(action.label)失败：\(error.localizedDescription)"
            }
        }
    }

    private var stateColor: Color {
        if liveEntry?.isUnhealthy == true { return .red }
        switch effectiveState {
        case .running: return .green
        case .paused: return .yellow
        case .restarting: return .orange
        case .dead: return .red
        case .exited, .created, .unknown: return .secondary
        }
    }

    private func inlineErrorBanner(_ message: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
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
}

// MARK: - Isolated Overview Pane (Zero Log State, Lazy Large Lists)

private struct ContainerOverviewPaneView: View {
    let liveEntry: ContainerEntry?
    let effectiveState: ContainerState
    let runtimeKind: ContainerRuntimeKind
    let stateColor: Color
    let inspectInfo: ContainerInspectInfo?
    let isLoadingInspect: Bool
    let inspectError: String?
    let onRetryInspect: () -> Void

    @State private var revealedSensitiveKeys: Set<String> = []
    @State private var envSearchText: String = ""
    @State private var showAllEnvVars: Bool = false
    @State private var showLabelsSection: Bool = false
    @State private var copiedIDBanner: Bool = false

    private static let collapsedEnvLimit = 12

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                resourceSummaryStrip

                if isLoadingInspect && inspectInfo == nil {
                    DetailCardContainer {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在按需拉取容器完整配置（\(runtimeKind.displayName) inspect）…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 10)
                    }
                } else if let inspectError, inspectInfo == nil {
                    DetailCardContainer {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("获取容器详细信息失败")
                                    .font(.callout.weight(.semibold))
                                Text(inspectError)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            Button("重试", action: onRetryInspect)
                                .liquidGlassButton()
                                .controlSize(.small)
                        }
                    }
                }

                if let info = inspectInfo {
                    basicMetadataCard(info)
                    networkAndPortsCard(info)
                    if !info.mounts.isEmpty {
                        mountsCard(info.mounts)
                    }
                    if !info.environment.isEmpty {
                        environmentCard(info.environment)
                    }
                    if !info.healthLogs.isEmpty {
                        healthLogsCard(info)
                    }
                    if !info.labels.isEmpty {
                        labelsCard(info.labels)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    private var resourceSummaryStrip: some View {
        let cpuText = liveEntry?.cpuPercent.map { MetricFormatters.formatPercent($0, decimals: 1) } ?? "--"
        let memText: String = {
            guard let used = liveEntry?.memoryUsedBytes else { return "--" }
            if let limit = liveEntry?.memoryLimitBytes, limit > 0 {
                return "\(MetricFormatters.formatBytes(used)) / \(MetricFormatters.formatBytes(limit))"
            }
            return MetricFormatters.formatBytes(used)
        }()
        let memPctText = liveEntry?.memoryPercent.map { MetricFormatters.formatPercent($0, decimals: 1) } ?? ""

        return HStack(spacing: 10) {
            kpiTile(
                title: "运行状态",
                value: effectiveState.label,
                subtitle: liveEntry?.healthBadge.map { "健康: \($0)" } ?? (liveEntry?.statusText ?? "--"),
                accent: stateColor
            )
            kpiTile(
                title: "CPU 使用率",
                value: cpuText,
                subtitle: inspectInfo?.pid.map { "宿主机 PID \($0)" } ?? "异步统计采样",
                accent: .blue
            )
            kpiTile(
                title: "内存占用",
                value: memText,
                subtitle: memPctText.isEmpty ? "容器内存统计" : "占比 \(memPctText)",
                accent: .purple
            )
            kpiTile(
                title: "重启次数",
                value: inspectInfo.map { "\($0.restartCount)" } ?? "--",
                subtitle: inspectInfo.map { "策略: \($0.restartPolicy)" } ?? "加载中",
                accent: (inspectInfo?.restartCount ?? 0) > 0 ? .orange : .secondary
            )
        }
    }

    private func kpiTile(title: String, value: String, subtitle: String, accent: Color) -> some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppTypography.fieldLabel)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func basicMetadataCard(_ info: ContainerInspectInfo) -> some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                DetailSectionHeader(title: "基本配置与运行参数", systemImage: "info.circle") {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(info.id, forType: .string)
                        copiedIDBanner = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            copiedIDBanner = false
                        }
                    } label: {
                        Label(copiedIDBanner ? "已复制 ID" : "复制完整 ID", systemImage: copiedIDBanner ? "checkmark" : "doc.on.doc")
                    }
                    .liquidGlassButton(prominent: copiedIDBanner)
                    .tint(copiedIDBanner ? .green : nil)
                    .controlSize(.small)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 8) {
                    metaRow("容器 ID", value: info.shortId, mono: true)
                    metaRow("镜像", value: info.image, mono: true)
                    metaRow("创建时间", value: formatISOTime(info.createdAt), mono: true)
                    metaRow("启动时间", value: formatISOTime(info.startedAt), mono: true)
                    if !info.finishedAt.isEmpty {
                        metaRow("停止时间", value: formatISOTime(info.finishedAt), mono: true)
                    }
                    if let exitCode = info.exitCode, !info.state.isRunning {
                        metaRow("退出码", value: info.oomKilled ? "\(exitCode) (OOMKilled)" : "\(exitCode)", mono: true)
                    }
                    metaRow("平台 / 驱动", value: [info.platform, info.driver].filter { !$0.isEmpty }.joined(separator: " · ").nonEmptyOrDash, mono: true)
                    metaRow("工作目录", value: info.workingDir.nonEmptyOrDash, mono: true)
                    if let project = info.composeProject {
                        metaRow("Compose 项目", value: [project, info.composeService].compactMap { $0 }.joined(separator: " / "), mono: true)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("启动命令")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(info.fullCommandLine)
                        .font(AppTypography.codeMeta)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private func networkAndPortsCard(_ info: ContainerInspectInfo) -> some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                DetailSectionHeader(title: "网络与端口映射", systemImage: "network") {
                    if !info.networkMode.isEmpty {
                        InlineMetricCounter(label: "模式", value: info.networkMode, color: .cyan)
                    }
                }

                if !info.ports.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("端口绑定")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        FlowChipsWrap(items: info.ports.map(\.displayString))
                    }
                }

                if !info.networks.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(info.networks) { net in
                            HStack(spacing: 10) {
                                Text(net.name)
                                    .font(AppTypography.rowPrimary)
                                    .frame(width: 140, alignment: .leading)
                                    .lineLimit(1)
                                Text(net.ipAddress.nonEmptyOrDash)
                                    .font(AppTypography.codeMeta)
                                    .textSelection(.enabled)
                                    .frame(width: 130, alignment: .leading)
                                Text("GW \(net.gateway.nonEmptyOrDash)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !net.macAddress.isEmpty {
                                    Text(net.macAddress)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                } else if info.ports.isEmpty {
                    Text("无独立网络或端口映射")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func mountsCard(_ mounts: [ContainerMountInfo]) -> some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                DetailSectionHeader(title: "存储挂载（Mounts）", systemImage: "externaldrive") {
                    InlineMetricCounter(label: "数量", value: "\(mounts.count)", color: .teal)
                }
                LazyVStack(spacing: 5) {
                    ForEach(mounts) { m in
                        HStack(spacing: 8) {
                            Text(m.type.uppercased())
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.teal)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.12), in: Capsule())
                            Text(m.source.nonEmptyOrDash)
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(m.destination)
                                .font(AppTypography.codeMeta)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            Text(m.readOnly ? "RO" : "RW")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(m.readOnly ? .orange : .green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background((m.readOnly ? Color.orange : Color.green).opacity(0.12), in: Capsule())
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }

    private func environmentCard(_ envVars: [ContainerEnvVar]) -> some View {
        let query = envSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? envVars : envVars.filter {
            $0.key.localizedStandardContains(query) || (!$0.isSensitive && $0.value.localizedStandardContains(query))
        }
        let shouldTruncate = query.isEmpty && !showAllEnvVars && filtered.count > Self.collapsedEnvLimit
        let visibleItems = shouldTruncate ? Array(filtered.prefix(Self.collapsedEnvLimit)) : filtered

        return DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                DetailSectionHeader(title: "环境变量", systemImage: "list.bullet.rectangle") {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField("搜索变量名…", text: $envSearchText)
                                .textFieldStyle(.plain)
                                .font(.caption)
                                .frame(width: 140)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.055), in: Capsule())

                        InlineMetricCounter(label: "项", value: "\(filtered.count)", color: .indigo)
                    }
                }

                LazyVStack(spacing: 4) {
                    ForEach(visibleItems) { item in
                        let isHiddenSecret = item.isSensitive && !revealedSensitiveKeys.contains(item.key)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.key)
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(.primary)
                                .frame(minWidth: 160, maxWidth: 220, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(isHiddenSecret ? "••••••••••••" : item.value)
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(isHiddenSecret ? .tertiary : .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if item.isSensitive {
                                Button {
                                    if revealedSensitiveKeys.contains(item.key) {
                                        revealedSensitiveKeys.remove(item.key)
                                    } else {
                                        revealedSensitiveKeys.insert(item.key)
                                    }
                                } label: {
                                    Image(systemName: isHiddenSecret ? "eye" : "eye.slash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 20)
                                }
                                .buttonStyle(.plain)
                                .pointingHandCursor()
                                .help(isHiddenSecret ? "显示敏感值" : "隐藏敏感值")
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }

                if query.isEmpty && filtered.count > Self.collapsedEnvLimit {
                    Button {
                        showAllEnvVars.toggle()
                    } label: {
                        Label(
                            showAllEnvVars ? "收起环境变量" : "展开全部 \(filtered.count) 项环境变量",
                            systemImage: showAllEnvVars ? "chevron.up" : "chevron.down"
                        )
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                }
            }
        }
    }

    private func healthLogsCard(_ info: ContainerInspectInfo) -> some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                DetailSectionHeader(title: "健康检查记录", systemImage: "heart.text.square") {
                    if let status = info.healthStatus {
                        InlineMetricCounter(label: "状态", value: status, color: status == "healthy" ? .green : .red)
                    }
                }
                ForEach(info.healthLogs.reversed()) { log in
                    HStack(alignment: .top, spacing: 8) {
                        Text(log.exitCode == 0 ? "PASS" : "FAIL(\(log.exitCode))")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(log.exitCode == 0 ? .green : .red)
                            .frame(width: 58, alignment: .leading)
                        Text(formatISOTime(log.start))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(width: 135, alignment: .leading)
                        Text(log.output.nonEmptyOrDash)
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
        }
    }

    private func labelsCard(_ labels: [ContainerLabelItem]) -> some View {
        DetailCardContainer {
            DisclosureGroup(isExpanded: $showLabelsSection) {
                LazyVStack(spacing: 4) {
                    ForEach(labels) { item in
                        HStack(spacing: 8) {
                            Text(item.key)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 180, maxWidth: 260, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.value)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack {
                    Label("Labels 标签", systemImage: "tag")
                        .font(AppTypography.subsectionTitle)
                    Spacer()
                    Text("\(labels.count) 项")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func metaRow(_ label: String, value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(mono ? AppTypography.codeMeta : AppTypography.rowPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatISOTime(_ raw: String) -> String {
        guard !raw.isEmpty else { return "--" }
        let clean = raw.replacingOccurrences(of: "T", with: " ")
        if let dot = clean.firstIndex(of: ".") {
            return String(clean[..<dot])
        }
        return clean.replacingOccurrences(of: "Z", with: "")
    }
}

// MARK: - Isolated Real-Time Logs Pane (Mounted ONLY When Visible, Event-Driven Coalescing)

private struct ContainerLogsPaneView: View {
    let store: MonitorStore
    let serverId: UUID
    let containerId: String

    @State private var logLines: [ContainerLogLine] = []
    @State private var filteredLogLines: [ContainerLogLine] = []
    @State private var logSearchText: String = ""
    @State private var showLogTimestamps: Bool = true
    @State private var autoScrollLogs: Bool = true
    @State private var logTailLines: Int = 200
    @State private var isLogStreaming: Bool = false
    @State private var logError: String?
    @State private var scrollToBottomToken: UInt64 = 0
    @State private var logSessionToken: UInt64 = 0
    @State private var pendingFlushTask: Task<Void, Never>?
    @State private var logCoordinator = ContainerLogStreamCoordinator(capacity: 3_000, coalesceMilliseconds: 65)

    private var visibleLogLines: [ContainerLogLine] {
        logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? logLines : filteredLogLines
    }

    var body: some View {
        DetailCardContainer(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isLogStreaming ? Color.green : (logError != nil ? Color.red : Color.secondary))
                            .frame(width: 7, height: 7)
                        Text(isLogStreaming ? "实时流式日志" : (logError != nil ? "流已断开" : "准备就绪"))
                            .font(AppTypography.fieldLabel.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("· \(visibleLogLines.count) 行")
                            .font(AppTypography.pillValue)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.045), in: Capsule())

                    Spacer(minLength: 6)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("过滤日志关键字…", text: $logSearchText)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .frame(width: 175)
                        if !logSearchText.isEmpty {
                            Button {
                                logSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.055), in: Capsule())

                    Menu {
                        ForEach([100, 200, 500, 1000], id: \.self) { count in
                            Button {
                                logTailLines = count
                            } label: {
                                HStack {
                                    Text("最近 \(count) 行")
                                    if logTailLines == count {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Tail \(logTailLines)")
                                .font(AppTypography.pillValue)
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(interactive: true)
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .pointingHandCursor()

                    LiquidGlassGroup(spacing: 6) {
                        HStack(spacing: 6) {
                            Button {
                                showLogTimestamps.toggle()
                            } label: {
                                Label("时间", systemImage: showLogTimestamps ? "clock.fill" : "clock")
                            }
                            .liquidGlassButton(prominent: showLogTimestamps)
                            .controlSize(.small)
                            .help(showLogTimestamps ? "隐藏时间戳" : "显示时间戳")

                            Button {
                                autoScrollLogs.toggle()
                                if autoScrollLogs {
                                    scrollToBottomToken &+= 1
                                }
                            } label: {
                                Label(autoScrollLogs ? "跟随" : "已暂停", systemImage: autoScrollLogs ? "arrow.down.to.line" : "pause.fill")
                            }
                            .liquidGlassButton(prominent: autoScrollLogs)
                            .tint(autoScrollLogs ? .accentColor : .orange)
                            .controlSize(.small)

                            Button {
                                Task {
                                    await logCoordinator.clear()
                                    logLines = []
                                    filteredLogLines = []
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .liquidGlassButton()
                            .controlSize(.small)
                            .help("清空当前缓冲日志")

                            Button {
                                logSessionToken &+= 1
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .liquidGlassButton()
                            .controlSize(.small)
                            .help("重新连接日志流")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                Divider().opacity(0.45)

                if let logError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text("日志流中断：\(logError)")
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            self.logError = nil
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
                    .padding(10)
                }

                ZStack(alignment: .bottomTrailing) {
                    ContainerLogTableView(
                        lines: visibleLogLines,
                        showTimestamps: showLogTimestamps,
                        autoScroll: autoScrollLogs,
                        scrollToBottomToken: scrollToBottomToken,
                        onUserScrolledAway: {
                            if autoScrollLogs {
                                autoScrollLogs = false
                            }
                        }
                    )

                    if !autoScrollLogs && !visibleLogLines.isEmpty {
                        Button {
                            autoScrollLogs = true
                            scrollToBottomToken &+= 1
                        } label: {
                            Label("回到底部", systemImage: "arrow.down.circle.fill")
                        }
                        .liquidGlassButton(prominent: true)
                        .controlSize(.small)
                        .padding(14)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .task(id: "\(containerId)-\(logTailLines)-\(logSessionToken)") {
            await runLiveLogStream()
        }
        .onChange(of: logSearchText) { _, newQuery in
            Task {
                await applyLogFilter(query: newQuery)
            }
        }
        .onDisappear {
            pendingFlushTask?.cancel()
            pendingFlushTask = nil
        }
    }

    private func runLiveLogStream() async {
        isLogStreaming = true
        logError = nil
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        await logCoordinator.clear()
        logLines = []
        filteredLogLines = []

        defer {
            pendingFlushTask?.cancel()
            pendingFlushTask = nil
            isLogStreaming = false
        }

        do {
            let stream = try await store.streamContainerLogs(
                containerId: containerId,
                on: serverId,
                tailLines: logTailLines,
                timestamps: true
            )
            for try await chunk in stream {
                if Task.isCancelled { break }
                if let batch = await logCoordinator.ingest(chunk) {
                    pendingFlushTask?.cancel()
                    pendingFlushTask = nil
                    await applyLogBatch(batch)
                } else {
                    scheduleEventDrivenFlush()
                }
            }
            if !Task.isCancelled, let finalBatch = await logCoordinator.finish() {
                await applyLogBatch(finalBatch)
            }
        } catch {
            if !Task.isCancelled {
                logError = error.localizedDescription
            }
        }
    }

    /// Event-driven one-shot 70ms coalescing flush: ZERO wakeups while log stream is idle.
    private func scheduleEventDrivenFlush() {
        guard pendingFlushTask == nil else { return }
        pendingFlushTask = Task {
            try? await Task.sleep(for: .milliseconds(70))
            pendingFlushTask = nil
            guard !Task.isCancelled else { return }
            if let batch = await logCoordinator.flushPendingIfNeeded() {
                await applyLogBatch(batch)
            }
        }
    }

    private func applyLogBatch(_ batch: ContainerLogBatch) async {
        let query = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [ContainerLogLine]
        if query.isEmpty {
            filtered = []
        } else {
            filtered = await logCoordinator.filteredLines(matching: query)
        }
        logLines = batch.lines
        filteredLogLines = filtered
    }

    private func applyLogFilter(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            filteredLogLines = []
            return
        }
        filteredLogLines = await logCoordinator.filteredLines(matching: trimmed)
    }
}

private struct FlowChipsWrap: View {
    let items: [String]

    var body: some View {
        MetadataFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(items, id: \.self) { text in
                Text(text)
                    .font(AppTypography.codeMeta)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(0.11), in: Capsule())
                    .textSelection(.enabled)
            }
        }
    }
}

private extension String {
    var nonEmptyOrDash: String {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "--" : t
    }
}

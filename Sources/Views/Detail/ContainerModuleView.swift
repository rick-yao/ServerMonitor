import SwiftUI

/// Read-only Docker / Podman container status & resource usage module for `ServerDetailView`.
struct ContainerModuleView: View {
    let summary: ContainerSummary

    private enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case running = "运行中"
        case stopped = "已停止"

        var id: String { rawValue }
    }

    private enum SortField: String, CaseIterable, Identifiable {
        case state
        case name
        case image
        case cpu
        case memory

        var id: String { rawValue }

        var defaultDescending: Bool {
            switch self {
            case .cpu, .memory:
                return true
            case .state, .name, .image:
                return false
            }
        }
    }

    private enum ContainerWidthTier: Equatable {
        case wide
        case medium
        case compact
        case tight
    }

    @State private var statusFilter: StatusFilter = .all
    @State private var searchText: String = ""
    @State private var sortField: SortField = .state
    @State private var isDescending: Bool = false
    @State private var hoveredID: String?
    @State private var widthTier: ContainerWidthTier = .wide

    private var showPortsColumn: Bool {
        widthTier == .wide
    }

    private var showImageColumn: Bool {
        widthTier == .wide || widthTier == .medium
    }

    private var showStoppedCounter: Bool {
        widthTier != .tight
    }

    private var statusColumnWidth: CGFloat {
        switch widthTier {
        case .wide: return 145
        case .medium: return 118
        case .compact, .tight: return 96
        }
    }

    private var runtimeName: String {
        summary.runtime?.displayName ?? "容器"
    }

    private var filteredAndSortedContainers: [ContainerEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = summary.containers.filter { container in
            switch statusFilter {
            case .all:
                break
            case .running:
                guard container.state.isRunning || container.state == .restarting || container.state == .paused else {
                    return false
                }
            case .stopped:
                guard !container.state.isRunning && container.state != .restarting && container.state != .paused else {
                    return false
                }
            }

            guard !query.isEmpty else { return true }
            return container.name.localizedStandardContains(query)
                || container.image.localizedStandardContains(query)
                || container.statusText.localizedStandardContains(query)
                || container.ports.localizedStandardContains(query)
                || container.id.localizedStandardContains(query)
        }

        return filtered.sorted { lhs, rhs in
            switch sortField {
            case .state:
                let lhsRank = stateSortRank(lhs)
                let rhsRank = stateSortRank(rhs)
                if lhsRank != rhsRank {
                    return isDescending ? (lhsRank > rhsRank) : (lhsRank < rhsRank)
                }
                let lhsCpu = lhs.cpuPercent ?? -1
                let rhsCpu = rhs.cpuPercent ?? -1
                if lhsCpu != rhsCpu {
                    return lhsCpu > rhsCpu
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending

            case .name:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame {
                    return isDescending ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
                }
                return lhs.id < rhs.id

            case .image:
                let cmp = lhs.image.localizedStandardCompare(rhs.image)
                if cmp != .orderedSame {
                    return isDescending ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending

            case .cpu:
                let lhsVal = lhs.cpuPercent ?? -1
                let rhsVal = rhs.cpuPercent ?? -1
                if lhsVal != rhsVal {
                    return isDescending ? (lhsVal > rhsVal) : (lhsVal < rhsVal)
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending

            case .memory:
                let lhsVal = lhs.memoryUsedBytes ?? 0
                let rhsVal = rhs.memoryUsedBytes ?? 0
                if lhsVal != rhsVal {
                    return isDescending ? (lhsVal > rhsVal) : (lhsVal < rhsVal)
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                DetailSectionHeader(title: "容器状态（\(runtimeName)）", systemImage: "shippingbox") {
                    if summary.availability == .ok {
                        HStack(spacing: 6) {
                            inlineCounter(label: "运行", value: "\(summary.runningCount)", color: .green)
                            if showStoppedCounter {
                                inlineCounter(label: "停止", value: "\(summary.stoppedCount)", color: .secondary)
                            }
                            if summary.abnormalCount > 0 {
                                inlineCounter(label: "异常", value: "\(summary.abnormalCount)", color: .orange)
                            }
                            inlineCounter(label: "总计", value: "\(summary.totalCount)", color: .blue)
                        }
                    } else {
                        statusAvailabilityPill
                    }
                }

                switch summary.availability {
                case .ok:
                    if summary.containers.isEmpty {
                        emptyNotice(
                            icon: "shippingbox",
                            color: .secondary,
                            title: "当前主机已安装 \(runtimeName)，暂无容器",
                            subtitle: nil
                        )
                    } else {
                        filterToolbar
                        containerTable
                    }

                case .permissionDenied:
                    emptyNotice(
                        icon: "lock.shield",
                        color: .orange,
                        title: "检测到 \(runtimeName)，但当前 SSH 用户无权限访问容器守护进程",
                        subtitle: "可将当前用户加入 docker 用户组后重新建立会话（如 usermod -aG docker $USER）。"
                    )

                case .daemonStopped:
                    emptyNotice(
                        icon: "pause.circle",
                        color: .secondary,
                        title: "检测到 \(runtimeName)，但容器服务当前未运行",
                        subtitle: summary.errorDetail
                    )

                case .error:
                    emptyNotice(
                        icon: "exclamationmark.triangle",
                        color: .orange,
                        title: "获取 \(runtimeName) 容器状态失败",
                        subtitle: summary.errorDetail
                    )

                case .unavailable:
                    EmptyView()
                }
            }
            .onGeometryChange(for: ContainerWidthTier.self) { proxy in
                let w = proxy.size.width
                if w >= 780 { return .wide }
                if w >= 580 { return .medium }
                if w >= 520 { return .compact }
                return .tight
            } action: { newTier in
                if newTier != widthTier {
                    widthTier = newTier
                }
            }
        }
    }

    // MARK: - Header Helpers

    private func inlineCounter(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(label)
                .font(AppTypography.fieldLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(AppTypography.pillValue)
                .monospacedDigit()
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.045), in: Capsule())
    }

    @ViewBuilder
    private var statusAvailabilityPill: some View {
        switch summary.availability {
        case .permissionDenied:
            inlineCounter(label: "权限不足", value: runtimeName, color: .orange)
        case .daemonStopped:
            inlineCounter(label: "服务未运行", value: runtimeName, color: .secondary)
        case .error:
            inlineCounter(label: "采集异常", value: runtimeName, color: .orange)
        case .ok, .unavailable:
            EmptyView()
        }
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                statusFilterPicker
                Spacer(minLength: 8)
                searchField(width: 185)
            }

            VStack(alignment: .leading, spacing: 6) {
                statusFilterPicker
                searchField(width: nil)
            }
        }
    }

    private var statusFilterPicker: some View {
        Picker("筛选状态", selection: $statusFilter) {
            ForEach(StatusFilter.allCases) { filter in
                Text(filter.rawValue).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 186)
        .pointingHandCursor()
    }

    private func searchField(width: CGFloat?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField("筛选容器名、镜像或端口…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.caption)
                .textContentType(nil)
                .autocorrectionDisabled(true)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .frame(minWidth: width ?? 120, maxWidth: width ?? .infinity)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - Table

    private var containerTable: some View {
        let rows = filteredAndSortedContainers
        let rowUnitHeight: CGFloat = showImageColumn ? 30 : 42
        let estimatedHeight = min(280, max(82, CGFloat(rows.count) * rowUnitHeight + 4))

        return VStack(spacing: 0) {
            tableHeaderRow
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05))

            Divider()
                .opacity(0.6)

            if rows.isEmpty {
                Text("没有符合筛选条件的容器")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 68)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, container in
                            containerRow(container, isEven: index.isMultiple(of: 2))
                        }
                    }
                }
                .frame(height: estimatedHeight)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    private var tableHeaderRow: some View {
        HStack(spacing: 8) {
            sortableHeaderButton(.name, label: "容器名称", alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if showImageColumn {
                sortableHeaderButton(.image, label: "镜像", alignment: .leading)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }

            sortableHeaderButton(.state, label: "状态", alignment: .leading)
                .frame(width: statusColumnWidth, alignment: .leading)

            if showPortsColumn {
                Text("端口")
                    .font(AppTypography.tableHeader)
                    .tracking(0.3)
                    .foregroundStyle(.secondary)
                    .frame(width: 112, alignment: .leading)
            }

            sortableHeaderButton(.cpu, label: "CPU%", alignment: .trailing)
                .frame(width: 60, alignment: .trailing)

            sortableHeaderButton(.memory, label: "内存", alignment: .trailing)
                .frame(width: 82, alignment: .trailing)
        }
    }

    private func sortableHeaderButton(_ field: SortField, label: String, alignment: Alignment) -> some View {
        let isActive = sortField == field
        return Button {
            if sortField == field {
                isDescending.toggle()
            } else {
                sortField = field
                isDescending = field.defaultDescending
            }
        } label: {
            HStack(spacing: 2) {
                if alignment == .trailing, isActive {
                    sortChevron
                }
                Text(label)
                    .font(AppTypography.tableHeader)
                    .tracking(0.3)
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                if alignment == .leading, isActive {
                    sortChevron
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private var sortChevron: some View {
        Image(systemName: isDescending ? "chevron.down" : "chevron.up")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.accentColor)
    }

    private func containerRow(_ container: ContainerEntry, isEven: Bool) -> some View {
        let isHovered = hoveredID == container.id
        let dotColor = stateDotColor(for: container)

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)

                    Text(container.name)
                        .font(AppTypography.rowPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let health = container.healthBadge {
                        Text(health == "healthy" ? "健康" : (health == "unhealthy" ? "异常" : "启动中"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(health == "healthy" ? .green : (health == "unhealthy" ? .red : .orange))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                (health == "healthy" ? Color.green : (health == "unhealthy" ? Color.red : Color.orange))
                                    .opacity(0.13),
                                in: Capsule()
                            )
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if !showImageColumn, !container.image.isEmpty {
                    Text(container.image)
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 12.5)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .help("ID: \(container.id)\n名称: \(container.name)\n镜像: \(container.image)\n状态: \(container.statusText)\(container.ports.isEmpty ? "" : "\n端口: \(container.ports)")")

            if showImageColumn {
                Text(container.image)
                    .font(AppTypography.rowSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .help(container.image)
            }

            Text(container.statusText.isEmpty ? container.state.label : container.statusText)
                .font(AppTypography.rowSecondary)
                .foregroundStyle(container.state.isRunning ? Color.primary.opacity(0.9) : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: statusColumnWidth, alignment: .leading)
                .help(container.statusText)

            if showPortsColumn {
                Text(container.compactPorts)
                    .font(AppTypography.codeMeta)
                    .foregroundStyle(container.compactPorts == "--" ? .tertiary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 112, alignment: .leading)
                    .help(container.ports.isEmpty ? "未暴露端口" : container.ports)
            }

            if let cpu = container.cpuPercent {
                Text(formatPercent(cpu))
                    .font(cpu >= 30 ? AppTypography.metricValueStrong : AppTypography.metricValue)
                    .foregroundStyle(cpuValueColor(cpu))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 60, alignment: .trailing)
            } else {
                Text("--")
                    .font(AppTypography.metricValue)
                    .foregroundStyle(.tertiary)
                    .frame(width: 60, alignment: .trailing)
            }

            if let memBytes = container.memoryUsedBytes {
                Text(formatBytes(memBytes))
                    .font((container.memoryPercent ?? 0) >= 20 ? AppTypography.metricValueStrong : AppTypography.metricValue)
                    .foregroundStyle(memoryValueColor(container.memoryPercent ?? 0))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 82, alignment: .trailing)
                    .help(memoryTooltip(for: container))
            } else {
                Text("--")
                    .font(AppTypography.metricValue)
                    .foregroundStyle(.tertiary)
                    .frame(width: 82, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            isHovered
                ? Color.accentColor.opacity(0.09)
                : (isEven ? Color.clear : Color.primary.opacity(0.02))
        )
        .onHover { hovering in
            if hovering {
                hoveredID = container.id
            } else if hoveredID == container.id {
                hoveredID = nil
            }
        }
    }

    private func emptyNotice(icon: String, color: Color, title: String, subtitle: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func stateSortRank(_ container: ContainerEntry) -> Int {
        if container.isUnhealthy || container.state == .restarting { return 0 }
        switch container.state {
        case .running: return 1
        case .paused: return 2
        case .dead: return 3
        case .exited: return 4
        case .created: return 5
        case .restarting: return 0
        case .unknown: return 6
        }
    }

    private func stateDotColor(for container: ContainerEntry) -> Color {
        if container.isUnhealthy { return .red }
        switch container.state {
        case .running: return .green
        case .paused: return .yellow
        case .restarting: return .orange
        case .dead: return .red
        case .exited, .created, .unknown: return .secondary
        }
    }

    private func cpuValueColor(_ value: Double) -> Color {
        if value >= 80 { return .red }
        if value >= 30 { return .orange }
        return .primary
    }

    private func memoryValueColor(_ percent: Double) -> Color {
        if percent >= 30 { return .orange }
        if percent >= 15 { return .blue }
        return .primary
    }

    private func memoryTooltip(for container: ContainerEntry) -> String {
        guard let used = container.memoryUsedBytes else { return "暂无内存统计" }
        var parts = ["已用 \(formatBytes(used))"]
        if let limit = container.memoryLimitBytes, limit > 0 {
            parts.append("上限 \(formatBytes(limit))")
        }
        if let pct = container.memoryPercent {
            parts.append("占比 \(formatPercent(pct))")
        }
        return parts.joined(separator: " · ")
    }
}

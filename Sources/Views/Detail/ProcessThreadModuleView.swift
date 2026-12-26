import SwiftUI

/// Compact Process & scheduler thread header paired with an internally-scrollable sortable Top 20 table.
struct ProcessThreadModuleView: View {
    let summary: ProcessThreadSummary
    let processes: [ProcessEntry]

    private enum SortField: String, CaseIterable, Identifiable, Sendable {
        case cpu
        case memory
        case threads
        case pid
        case command

        var id: String { rawValue }

        var defaultDescending: Bool {
            switch self {
            case .cpu, .memory, .threads:
                return true
            case .pid, .command:
                return false
            }
        }
    }

    private enum ProcessWidthTier: Equatable {
        case full
        case compactHeader
        case noUser
        case minimal
    }

    @State private var sortField: SortField = .cpu
    @State private var isDescending: Bool = true
    @State private var hoveredPID: Int?
    @State private var widthTier: ProcessWidthTier = .full

    private var showUserColumn: Bool {
        widthTier == .full || widthTier == .compactHeader
    }

    private var showThreadsColumn: Bool {
        widthTier != .minimal
    }

    private var showExtraCounters: Bool {
        widthTier == .full
    }

    private var sortedProcesses: [ProcessEntry] {
        processes.sorted { lhs, rhs in
            switch sortField {
            case .cpu:
                if lhs.cpuPercent != rhs.cpuPercent {
                    return isDescending ? (lhs.cpuPercent > rhs.cpuPercent) : (lhs.cpuPercent < rhs.cpuPercent)
                }
                return lhs.pid < rhs.pid
            case .memory:
                if lhs.memoryPercent != rhs.memoryPercent {
                    return isDescending ? (lhs.memoryPercent > rhs.memoryPercent) : (lhs.memoryPercent < rhs.memoryPercent)
                }
                return lhs.pid < rhs.pid
            case .threads:
                if lhs.threadCount != rhs.threadCount {
                    return isDescending ? (lhs.threadCount > rhs.threadCount) : (lhs.threadCount < rhs.threadCount)
                }
                if lhs.cpuPercent != rhs.cpuPercent {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.pid < rhs.pid
            case .pid:
                if lhs.pid != rhs.pid {
                    return isDescending ? (lhs.pid > rhs.pid) : (lhs.pid < rhs.pid)
                }
                return false
            case .command:
                let comparison = lhs.command.localizedStandardCompare(rhs.command)
                if comparison != .orderedSame {
                    return isDescending ? (comparison == .orderedDescending) : (comparison == .orderedAscending)
                }
                return lhs.pid < rhs.pid
            }
        }
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 8) {
                // Header with inline process/thread counters (saves an entire vertical band!)
                DetailSectionHeader(title: "进程与线程 (Top 20)", systemImage: "list.bullet.rectangle.portrait") {
                    HStack(spacing: 6) {
                        inlineCounter(label: "进程", value: formatCount(summary.totalProcesses), color: .blue)
                        inlineCounter(label: "线程", value: formatCount(summary.totalThreads), color: .purple)
                        if showExtraCounters {
                            inlineCounter(label: "运行", value: formatCount(summary.runningThreads), color: .green)
                            inlineCounter(
                                label: "阻塞",
                                value: formatCount(summary.blockedThreads),
                                color: summary.blockedThreads > 0 ? .orange : .secondary
                            )
                        }
                    }
                }

                if processes.isEmpty {
                    emptyProcessNotice
                } else {
                    processTable
                }
            }
            .onGeometryChange(for: ProcessWidthTier.self) { proxy in
                let w = proxy.size.width
                if w >= 500 { return .full }
                if w >= 460 { return .compactHeader }
                if w >= 390 { return .noUser }
                return .minimal
            } action: { newTier in
                if newTier != widthTier {
                    widthTier = newTier
                }
            }
        }
    }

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

    private var processTable: some View {
        let rows = sortedProcesses
        return VStack(spacing: 0) {
            tableHeaderRow
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05))

            Divider()
                .opacity(0.6)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, proc in
                        processRow(proc, isEven: index.isMultiple(of: 2))
                    }
                }
            }
            .frame(minHeight: 218, idealHeight: 256, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
    }

    private var tableHeaderRow: some View {
        HStack(spacing: 8) {
            sortableHeaderButton(.pid, label: "PID", alignment: .leading)
                .frame(width: 58, alignment: .leading)

            sortableHeaderButton(.command, label: "进程名", alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if showUserColumn {
                Text("用户")
                    .font(AppTypography.tableHeader)
                    .tracking(0.3)
                    .foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .leading)
            }

            if showThreadsColumn {
                sortableHeaderButton(.threads, label: "线程", alignment: .trailing)
                    .frame(width: 50, alignment: .trailing)
            }

            sortableHeaderButton(.cpu, label: "CPU%", alignment: .trailing)
                .frame(width: 62, alignment: .trailing)

            sortableHeaderButton(.memory, label: "内存%", alignment: .trailing)
                .frame(width: 58, alignment: .trailing)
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

    private func processRow(_ proc: ProcessEntry, isEven: Bool) -> some View {
        let isHovered = hoveredPID == proc.pid

        return HStack(spacing: 8) {
            Text("\(proc.pid)")
                .font(AppTypography.codeMeta)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 58, alignment: .leading)

            Text(proc.command)
                .font(AppTypography.rowPrimary)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .help(proc.command)

            if showUserColumn {
                Text(proc.user)
                    .font(AppTypography.rowSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 72, alignment: .leading)
            }

            if showThreadsColumn {
                Text(formatCount(proc.threadCount))
                    .font(AppTypography.metricValue)
                    .foregroundStyle(proc.threadCount >= 50 ? Color.purple : Color.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: 50, alignment: .trailing)
            }

            Text(formatPercent(proc.cpuPercent))
                .font(proc.cpuPercent >= 20 ? AppTypography.metricValueStrong : AppTypography.metricValue)
                .foregroundStyle(cpuValueColor(proc.cpuPercent))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 62, alignment: .trailing)

            Text(formatPercent(proc.memoryPercent))
                .font(proc.memoryPercent >= 15 ? AppTypography.metricValueStrong : AppTypography.metricValue)
                .foregroundStyle(memoryValueColor(proc.memoryPercent))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(
            isHovered
                ? Color.accentColor.opacity(0.09)
                : (isEven ? Color.clear : Color.primary.opacity(0.02))
        )
        .onHover { hovering in
            if hovering {
                hoveredPID = proc.pid
            } else if hoveredPID == proc.pid {
                hoveredPID = nil
            }
        }
    }

    private func cpuValueColor(_ value: Double) -> Color {
        if value >= 80 { return .red }
        if value >= 30 { return .orange }
        return .primary
    }

    private func memoryValueColor(_ value: Double) -> Color {
        if value >= 30 { return .orange }
        if value >= 15 { return .blue }
        return .primary
    }

    private var emptyProcessNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text("当前帧暂未包含进程列表，稍后将随下次采样自动刷新。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 218)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

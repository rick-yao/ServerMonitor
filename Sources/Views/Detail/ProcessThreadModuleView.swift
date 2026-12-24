import SwiftUI

/// Process & scheduler thread summary strip paired with a sortable Top 20 processes table.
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

        var title: String {
            switch self {
            case .cpu: return "CPU%"
            case .memory: return "内存%"
            case .threads: return "线程数"
            case .pid: return "PID"
            case .command: return "进程名"
            }
        }

        var defaultDescending: Bool {
            switch self {
            case .cpu, .memory, .threads:
                return true
            case .pid, .command:
                return false
            }
        }
    }

    @State private var sortField: SortField = .cpu
    @State private var isDescending: Bool = true
    @State private var hoveredPID: Int?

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
            VStack(alignment: .leading, spacing: 14) {
                DetailSectionHeader(title: "进程与线程（Top 20）", systemImage: "list.bullet.rectangle.portrait") {
                    Text("点击列标题可切换排序")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                summaryPillsStrip

                if processes.isEmpty {
                    emptyProcessNotice
                } else {
                    processTable
                }
            }
        }
    }

    private var summaryPillsStrip: some View {
        let columns = [
            GridItem(.adaptive(minimum: 155, maximum: 260), spacing: 10)
        ]

        return LazyVGrid(columns: columns, spacing: 8) {
            metricPill(
                title: "总进程数",
                value: formatCount(summary.totalProcesses),
                icon: "square.grid.2x2",
                color: .blue
            )
            metricPill(
                title: "总线程数",
                value: formatCount(summary.totalThreads),
                icon: "point.3.connected.trianglepath.dotted",
                color: .purple
            )
            metricPill(
                title: "运行中 (Running)",
                value: formatCount(summary.runningThreads),
                icon: "bolt.fill",
                color: .green
            )
            metricPill(
                title: "阻塞中 (Blocked)",
                value: formatCount(summary.blockedThreads),
                icon: "hourglass",
                color: summary.blockedThreads > 0 ? .orange : .secondary
            )
        }
    }

    private func metricPill(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var processTable: some View {
        VStack(spacing: 0) {
            tableHeaderRow
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.05))

            Divider()
                .opacity(0.6)

            LazyVStack(spacing: 0) {
                ForEach(Array(sortedProcesses.enumerated()), id: \.element.id) { index, proc in
                    processRow(proc, isEven: index.isMultiple(of: 2))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
    }

    private var tableHeaderRow: some View {
        HStack(spacing: 10) {
            sortableHeaderButton(.pid, label: "PID", alignment: .leading)
                .frame(width: 68, alignment: .leading)

            sortableHeaderButton(.command, label: "进程名", alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("用户")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)

            sortableHeaderButton(.threads, label: "线程数", alignment: .trailing)
                .frame(width: 72, alignment: .trailing)

            sortableHeaderButton(.cpu, label: "CPU%", alignment: .trailing)
                .frame(width: 82, alignment: .trailing)

            sortableHeaderButton(.memory, label: "内存%", alignment: .trailing)
                .frame(width: 78, alignment: .trailing)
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
            HStack(spacing: 3) {
                if alignment == .trailing, isActive {
                    sortChevron
                }
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                if alignment == .leading, isActive {
                    sortChevron
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sortChevron: some View {
        Image(systemName: isDescending ? "chevron.down" : "chevron.up")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color.accentColor)
    }

    private func processRow(_ proc: ProcessEntry, isEven: Bool) -> some View {
        let isHovered = hoveredPID == proc.pid

        return HStack(spacing: 10) {
            Text("\(proc.pid)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 68, alignment: .leading)

            Text(proc.command)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(proc.command)

            Text(proc.user)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 92, alignment: .leading)

            Text(formatCount(proc.threadCount))
                .font(.caption)
                .foregroundStyle(proc.threadCount >= 50 ? Color.purple : Color.primary)
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)

            Text(formatPercent(proc.cpuPercent))
                .font(.caption.weight(proc.cpuPercent >= 20 ? .semibold : .regular))
                .foregroundStyle(cpuValueColor(proc.cpuPercent))
                .monospacedDigit()
                .frame(width: 82, alignment: .trailing)

            Text(formatPercent(proc.memoryPercent))
                .font(.caption.weight(proc.memoryPercent >= 15 ? .semibold : .regular))
                .foregroundStyle(memoryValueColor(proc.memoryPercent))
                .monospacedDigit()
                .frame(width: 78, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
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
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 22)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

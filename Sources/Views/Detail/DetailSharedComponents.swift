import SwiftUI

/// Unified semantic color palette for server telemetry thresholds across Detail & Overview views.
enum MetricPalette {
    static func usageColor(
        _ percent: Double,
        warning: Double = 70,
        critical: Double = 88,
        normal: Color = .blue
    ) -> Color {
        if percent >= critical { return .red }
        if percent >= warning { return .orange }
        return normal
    }

    static func processCpuColor(_ percent: Double) -> Color {
        if percent >= 80 { return .red }
        if percent >= 30 { return .orange }
        return .primary
    }

    static func processMemoryColor(_ percent: Double) -> Color {
        if percent >= 30 { return .orange }
        if percent >= 15 { return .blue }
        return .primary
    }

    static func temperatureColor(_ celsius: Double) -> Color {
        if celsius >= 80 { return .red }
        if celsius >= 65 { return .orange }
        return .teal
    }
}

/// Shared zero-jitter horizontal capsule progress bar used across CPU, Memory, Disk, GPU, and Overview cards.
struct CapsuleProgressBar: View {
    let ratio: Double
    let tint: Color
    var height: CGFloat = 5.5
    var useGradient: Bool = false

    private var clamped: Double {
        min(1.0, max(0.0, ratio.isFinite ? ratio : 0))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.08))
            if clamped > 0.002 {
                if useGradient {
                    Capsule()
                        .fill(tint.gradient)
                        .scaleEffect(x: max(0.015, clamped), y: 1, anchor: .leading)
                } else {
                    Capsule()
                        .fill(tint)
                        .scaleEffect(x: max(0.015, clamped), y: 1, anchor: .leading)
                }
            }
        }
        .clipShape(Capsule())
        .frame(height: height)
    }
}

/// Shared inline status/count badge pill used in Process & Container module headers.
struct InlineMetricCounter: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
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
}

/// Shared sortable table column header button with active indicator chevron & pointing-hand cursor.
struct SortableColumnHeader: View {
    let label: String
    let isActive: Bool
    let isDescending: Bool
    let alignment: Alignment
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                if alignment == .trailing, isActive {
                    chevron
                }
                Text(label)
                    .font(AppTypography.tableHeader)
                    .tracking(0.3)
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                if alignment == .leading, isActive {
                    chevron
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private var chevron: some View {
        Image(systemName: isDescending ? "chevron.down" : "chevron.up")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.accentColor)
    }
}

/// Shared server action context menu reused across MainWindow sidebar rows and OverviewWall cards.
/// Automatically hides edit/delete/disconnect actions for the immutable built-in local Mac host.
struct ServerContextMenuContent: View {
    let server: ServerRuntimeState
    let store: MonitorStore
    let onRequestDelete: (ServerConfig) -> Void
    var onOpenSettings: (() -> Void)? = nil

    var body: some View {
        let isPinned = store.isServerPinned(server.id)
        Button {
            store.togglePinServer(id: server.id)
        } label: {
            Label(
                isPinned ? "取消菜单栏置顶" : "置顶到菜单栏",
                systemImage: isPinned ? "pin.slash" : "pin"
            )
        }

        Divider()

        if server.config.isLocalHost {
            Button {
                store.reconnectServer(id: server.id)
            } label: {
                Label("刷新本机采集", systemImage: "arrow.clockwise")
            }

            if let onOpenSettings {
                Divider()
                Button {
                    onOpenSettings()
                } label: {
                    Label("在设置中管理本机监控…", systemImage: "gearshape")
                }
            }
        } else {
            Button {
                store.reconnectServer(id: server.id)
            } label: {
                Label("立即重连", systemImage: "arrow.clockwise")
            }

            Button {
                store.disconnectServer(id: server.id)
            } label: {
                Label("断开连接", systemImage: "bolt.slash")
            }
            .disabled(server.connectionState == .disconnected)

            Divider()

            Button {
                store.editingServer = server.config
            } label: {
                Label("编辑服务器…", systemImage: "pencil")
            }

            Button(role: .destructive) {
                onRequestDelete(server.config)
            } label: {
                Label("删除服务器", systemImage: "trash")
            }
        }
    }
}

import AppKit
import SwiftUI

// MARK: - Menu Bar Label

struct MenuBarLabelView: View {
    var store: MonitorStore

    init(store: MonitorStore) {
        self.store = store
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "server.rack")
            if !store.menuBarStatusText.isEmpty {
                Text(store.menuBarStatusText)
                    .monospacedDigit()
            }
        }
    }
}

// MARK: - Menu Bar Popover

struct MenuBarPopoverView: View {
    var store: MonitorStore

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    init(store: MonitorStore) {
        self.store = store
    }

    private var orderedServers: [ServerRuntimeState] {
        store.groupedServers.flatMap(\.servers)
    }

    var body: some View {
        VStack(spacing: 0) {
            popoverHeader
            Divider()
            serverListSection
            Divider()
            popoverFooter
        }
        .frame(width: 340)
    }

    // MARK: - Header

    private var popoverHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "server.rack")
                .foregroundStyle(.tint)
            Text("ServerMonitor")
                .font(.headline)

            if store.settings.demoModeEnabled {
                Text("演示")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.14), in: Capsule())
            }

            Spacer()

            Text("\(store.onlineCount)/\(store.servers.count) 在线")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Server List

    @ViewBuilder
    private var serverListSection: some View {
        if orderedServers.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("暂无已配置的服务器")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("打开主窗口添加") {
                    openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(orderedServers) { server in
                        MenuBarServerRow(
                            server: server,
                            settings: store.settings,
                            isPinned: store.settings.pinnedMenuBarServerID == server.id
                        ) {
                            store.selectSidebarItem(.server(server.id))
                            openMainWindow()
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 340)
        }
    }

    // MARK: - Footer

    private var popoverFooter: some View {
        HStack(spacing: 4) {
            footerButton("打开主窗口", systemImage: "macwindow") {
                openMainWindow()
            }

            footerButton("全部重连", systemImage: "arrow.clockwise") {
                if store.settings.demoModeEnabled {
                    for server in store.servers where !server.connectionState.isConnected {
                        store.connectServer(id: server.id)
                    }
                } else {
                    store.connectAllEnabled()
                }
            }
            .disabled(store.servers.isEmpty)

            Spacer()

            Button {
                openSettingsWindow()
            } label: {
                Text("设置…")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 4)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func footerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - Window Activation

    private func openMainWindow() {
        if let existing = NSApp.windows.first(where: { window in
            window.identifier?.rawValue.hasPrefix("main") == true
                && window.canBecomeMain
                && (window.isVisible || window.isMiniaturized)
        }) {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        store.handleMainWindowDidShow()
        NSApp.activate()
        dismiss()
    }

    private func openSettingsWindow() {
        openSettings()
        NSApp.activate()
        dismiss()
    }
}

// MARK: - Popover Server Row

private struct MenuBarServerRow: View {
    let server: ServerRuntimeState
    let settings: AppSettings
    let isPinned: Bool
    let onSelect: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ConnectionStatusDot(state: server.connectionState, size: 7)

                    Text(server.config.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    if server.connectionState.isConnected, let snapshot = server.latestSnapshot {
                        HStack(spacing: 8) {
                            Text("CPU \(MetricFormatters.formatPercent(snapshot.cpu.totalPercent, decimals: 0))")
                            Text("内存 \(MetricFormatters.formatPercent(snapshot.memory.usedPercent, decimals: 0))")
                        }
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                    } else {
                        Text(server.connectionState.shortBadgeLabel)
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(server.connectionState.indicatorColor)
                    }
                }

                HStack(spacing: 10) {
                    Text(server.config.displayAddress)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 6)

                    if server.connectionState.isConnected, let snapshot = server.latestSnapshot {
                        let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
                        let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
                        HStack(spacing: 6) {
                            Text("↓\(MetricFormatters.formatSpeed(rx, unit: settings.speedUnit))")
                                .foregroundStyle(.blue)
                            Text("↑\(MetricFormatters.formatSpeed(tx, unit: settings.speedUnit))")
                                .foregroundStyle(.green)
                        }
                        .font(.caption2.monospacedDigit())
                    } else if let error = server.connectionState.errorDetail {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

#Preview("菜单栏弹出面板") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.menubar")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    return MenuBarPopoverView(store: store)
}

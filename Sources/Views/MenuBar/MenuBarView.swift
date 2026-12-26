import AppKit
import SwiftUI

// MARK: - Menu Bar Label

struct MenuBarLabelView: View {
    var store: MonitorStore
    var onReady: ((@escaping () -> Void) -> Void)?

    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    init(store: MonitorStore, onReady: ((@escaping () -> Void) -> Void)? = nil) {
        self.store = store
        self.onReady = onReady
    }

    var body: some View {
        HStack(spacing: 4) {
            menuBarIcon
            if !store.menuBarStatusText.isEmpty {
                Text(store.menuBarStatusText)
                    .monospacedDigit()
            }
        }
        .onAppear {
            onReady? {
                openWindow(id: "main")
            }
        }
    }

    @ViewBuilder
    private var menuBarIcon: some View {
        if let pinned = store.explicitlyPinnedServer {
            Image(
                nsImage: MenuBarIconRenderer.badgedServerIcon(
                    isConnected: pinned.connectionState.isConnected,
                    isDarkMode: colorScheme == .dark
                )
            )
            .renderingMode(.original)
        } else {
            Image(systemName: "server.rack")
        }
    }
}

/// Renders a fixed-width (`18x18` pt, 2x Retina bitmap) menu bar `server.rack` icon
/// with an embedded bottom-right green/gray connection dot, keeping the status item width unchanged.
@MainActor
enum MenuBarIconRenderer {
    private struct CacheKey: Hashable {
        let isConnected: Bool
        let isDarkMode: Bool
    }

    private static var cache: [CacheKey: NSImage] = [:]
    private static var cachedTemplateCutout: NSImage?

    /// Returns a native macOS template (`isTemplate = true`) 18x18pt `server.rack` icon with a
    /// transparent bottom-right circular cutout so macOS automatically tints the icon white on
    /// dark menu bars / dark wallpapers and black on light menu bars across all displays.
    static func templateServerIconWithCutout() -> NSImage {
        if let cached = cachedTemplateCutout {
            return cached
        }

        let pointSize = NSSize(width: 18, height: 18)
        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pointSize.width * scale),
            pixelsHigh: Int(pointSize.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor") ?? NSImage()
            fallback.isTemplate = true
            return fallback
        }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        if let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = graphicsContext
            let cgContext = graphicsContext.cgContext
            cgContext.interpolationQuality = .high
            cgContext.setAllowsAntialiasing(true)
            cgContext.setShouldAntialias(true)

            let rect = NSRect(origin: .zero, size: pointSize)
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.black]))

            if let symbol = NSImage(
                systemSymbolName: "server.rack",
                accessibilityDescription: "ServerMonitor"
            )?.withSymbolConfiguration(config) {
                let symbolSize = symbol.size
                let drawRect = NSRect(
                    x: (rect.width - symbolSize.width) * 0.5,
                    y: (rect.height - symbolSize.height) * 0.5,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                symbol.draw(in: drawRect)
            }

            // Punch clean bottom-right circular cutout (matches flipped dot rect at (11.25, 11.25, 5.5, 5.5))
            let cutoutRect = NSRect(x: 10.25, y: 0.25, width: 7.5, height: 7.5)
            cgContext.saveGState()
            cgContext.setBlendMode(.clear)
            NSBezierPath(ovalIn: cutoutRect).fill()
            cgContext.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        image.isTemplate = true
        cachedTemplateCutout = image
        return image
    }

    static func badgedServerIcon(isConnected: Bool, isDarkMode: Bool) -> NSImage {
        let key = CacheKey(isConnected: isConnected, isDarkMode: isDarkMode)
        if let cached = cache[key] {
            return cached
        }

        let pointSize = NSSize(width: 18, height: 18)
        let scale: CGFloat = 2.0
        let pixelWidth = Int(pointSize.width * scale)
        let pixelHeight = Int(pointSize.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor") ?? NSImage()
        }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        if let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = graphicsContext
            let cgContext = graphicsContext.cgContext
            cgContext.interpolationQuality = .high
            cgContext.setAllowsAntialiasing(true)
            cgContext.setShouldAntialias(true)

            let rect = NSRect(origin: .zero, size: pointSize)
            let symbolColor: NSColor = isDarkMode
                ? NSColor(white: 1.0, alpha: 0.94)
                : NSColor(white: 0.0, alpha: 0.88)

            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [symbolColor]))

            if let symbol = NSImage(
                systemSymbolName: "server.rack",
                accessibilityDescription: "ServerMonitor"
            )?.withSymbolConfiguration(config) {
                let symbolSize = symbol.size
                let drawRect = NSRect(
                    x: (rect.width - symbolSize.width) * 0.5,
                    y: (rect.height - symbolSize.height) * 0.5,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                symbol.draw(in: drawRect)
            }

            // Punch a clean transparent halo in the bottom-right corner strictly inside the 18x18 icon
            let cutoutRect = NSRect(x: 10.25, y: 0.25, width: 7.5, height: 7.5)
            cgContext.saveGState()
            cgContext.setBlendMode(.clear)
            NSBezierPath(ovalIn: cutoutRect).fill()
            cgContext.restoreGState()

            // Draw the solid status dot (green when connected, gray otherwise)
            let dotRect = NSRect(x: 11.25, y: 1.25, width: 5.5, height: 5.5)
            let dotColor: NSColor = if isConnected {
                NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
            } else if isDarkMode {
                NSColor(srgbRed: 0.62, green: 0.64, blue: 0.68, alpha: 1.0)
            } else {
                NSColor(srgbRed: 0.52, green: 0.54, blue: 0.58, alpha: 1.0)
            }
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        image.isTemplate = false
        cache[key] = image
        return image
    }
}

// MARK: - Menu Bar Popover

struct MenuBarPopoverView: View {
    var store: MonitorStore
    var onOpenMainWindow: () -> Void
    var onOpenSettings: () -> Void
    var onDismiss: () -> Void

    init(
        store: MonitorStore,
        onOpenMainWindow: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onDismiss = onDismiss
    }

    private var orderedServers: [ServerRuntimeState] {
        store.groupedServers.flatMap(\.servers)
    }

    private var pinnedServer: ServerRuntimeState? {
        store.explicitlyPinnedServer
    }

    private var unpinnedServers: [ServerRuntimeState] {
        guard let pinnedID = pinnedServer?.id else {
            return orderedServers
        }
        return orderedServers.filter { $0.id != pinnedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            popoverHeader
            Divider()
            contentSection
            Divider()
            popoverFooter
        }
        .frame(width: 360)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Body Content (Pinned Spotlight + Other Servers)

    @ViewBuilder
    private var contentSection: some View {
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
            VStack(spacing: 0) {
                // Priority Spotlight Box for the single pinned server
                if let pinned = pinnedServer {
                    MenuBarPinnedSpotlightCard(
                        server: pinned,
                        settings: store.settings,
                        onOpenDetail: {
                            store.selectSidebarItem(.server(pinned.id))
                            openMainWindow()
                        },
                        onUnpin: {
                            store.togglePinServer(id: pinned.id)
                        },
                        onReconnect: {
                            store.reconnectServer(id: pinned.id)
                        }
                    )
                    .padding(10)

                    if !unpinnedServers.isEmpty {
                        Divider()
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "pin")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("点击任意主机右侧的图钉，可将其置顶并优先展示详细运行状态（仅限 1 台）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.03))
                    Divider()
                }

                // Remaining server list
                if !unpinnedServers.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        if pinnedServer != nil {
                            Text("其他服务器（\(unpinnedServers.count)）")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.top, 7)
                                .padding(.bottom, 2)
                        }

                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(unpinnedServers) { server in
                                    MenuBarServerRow(
                                        server: server,
                                        settings: store.settings,
                                        isPinned: false,
                                        onSelect: {
                                            store.selectSidebarItem(.server(server.id))
                                            openMainWindow()
                                        },
                                        onTogglePin: {
                                            store.togglePinServer(id: server.id)
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .frame(maxHeight: pinnedServer != nil ? 210 : 320)
                    }
                }
            }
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
        onDismiss()
        onOpenMainWindow()
    }

    private func openSettingsWindow() {
        onDismiss()
        onOpenSettings()
    }
}

// MARK: - Pinned Server Spotlight Card

private struct MenuBarPinnedSpotlightCard: View {
    let server: ServerRuntimeState
    let settings: AppSettings
    let onOpenDetail: () -> Void
    let onUnpin: () -> Void
    let onReconnect: () -> Void

    @State private var isHovering: Bool = false

    private var primaryDiskMount: DiskMountMetrics? {
        guard let snapshot = server.latestSnapshot else { return nil }
        let realMounts = snapshot.filteredDiskMounts(showAll: false)
        return realMounts.first(where: { $0.mountPoint == "/" })
            ?? realMounts.max(by: { $0.usedPercent < $1.usedPercent })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Card Header: Pin badge + Name + Status + Latency + Unpin action
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                ConnectionStatusDot(state: server.connectionState, size: 7)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(server.config.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let info = server.staticInfo {
                            Text(info.coreSummary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    HStack(spacing: 5) {
                        Text(server.config.displayAddress)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let snapshot = server.latestSnapshot {
                            Text("·")
                            Text("运行 \(formatUptime(snapshot.uptimeSeconds))")
                                .monospacedDigit()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if server.connectionState.isConnected, let latency = server.latestSnapshot?.latencyMs {
                    Text(formatLatency(latency))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                } else if !server.connectionState.isConnected {
                    Button {
                        onReconnect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("立即重连")
                }

                Button {
                    onUnpin()
                } label: {
                    Image(systemName: "pin.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("取消置顶")
            }

            if let snapshot = server.latestSnapshot {
                // CPU + Memory 2-column bars
                HStack(spacing: 8) {
                    spotlightProgressTile(
                        title: "CPU",
                        percent: snapshot.cpu.totalPercent,
                        detail: "Load \(MetricFormatters.formatFixed(snapshot.cpu.load1, decimals: 2)) / \(MetricFormatters.formatFixed(snapshot.cpu.load5, decimals: 2))",
                        tint: usageColor(snapshot.cpu.totalPercent)
                    )

                    spotlightProgressTile(
                        title: "内存",
                        percent: snapshot.memory.usedPercent,
                        detail: "\(formatBytes(snapshot.memory.usedBytes)) / \(formatBytes(snapshot.memory.totalBytes))",
                        tint: usageColor(snapshot.memory.usedPercent)
                    )
                }

                // Network speed + cumulative traffic
                let includeVirtual = settings.showVirtualNetworkInterfaces
                let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: includeVirtual)
                let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: includeVirtual)
                let bootRx = snapshot.network.totalBootRxBytes(includeVirtual: includeVirtual)
                let bootTx = snapshot.network.totalBootTxBytes(includeVirtual: includeVirtual)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("实时网速")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text("↓\(formatSpeed(rx, unit: settings.speedUnit))")
                                .foregroundStyle(.blue)
                            Text("↑\(formatSpeed(tx, unit: settings.speedUnit))")
                                .foregroundStyle(.green)
                        }
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()
                        .frame(height: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.network.vnstat != nil ? "今日流量 (vnstat)" : "开机累计流量")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        if let vn = snapshot.network.vnstat {
                            Text("↓\(formatBytes(vn.todayRxBytes)) ↑\(formatBytes(vn.todayTxBytes))")
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .lineLimit(1)
                        } else {
                            Text("↓\(formatBytes(bootRx)) ↑\(formatBytes(bootTx))")
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                // Disk + Threads compact bottom strip
                HStack(spacing: 10) {
                    if let disk = primaryDiskMount {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text("\(disk.mountPoint) \(formatPercent(disk.usedPercent, decimals: 0))")
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                        }
                        .help("\(disk.mountPoint): \(formatBytes(disk.usedBytes)) / \(formatBytes(disk.totalBytes))")
                    }

                    Text("I/O 读\(formatSpeed(snapshot.diskIO.readBytesPerSec, unit: .bytesPerSec)) 写\(formatSpeed(snapshot.diskIO.writeBytesPerSec, unit: .bytesPerSec))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    Text("线程 \(formatCount(snapshot.processSummary.totalThreads))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if snapshot.containers.hasRuntime {
                    spotlightContainerSection(snapshot.containers)
                }
            } else {
                HStack(spacing: 6) {
                    Text(server.connectionState.errorDetail ?? server.connectionState.statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(isHovering ? 0.11 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isHovering ? 0.45 : 0.25), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .onTapGesture {
            onOpenDetail()
        }
    }

    private func spotlightProgressTile(title: String, percent: Double, detail: String, tint: Color) -> some View {
        let ratio = min(1.0, max(0.0, percent / 100.0))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatPercent(percent, decimals: 1))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .monospacedDigit()
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                if ratio > 0.002 {
                    Capsule()
                        .fill(tint)
                        .scaleEffect(x: max(0.02, ratio), y: 1, anchor: .leading)
                }
            }
            .clipShape(Capsule())
            .frame(height: 5)

            Text(detail)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func usageColor(_ percent: Double) -> Color {
        if percent >= 85 { return .red }
        if percent >= 65 { return .orange }
        return .blue
    }

    @ViewBuilder
    private func spotlightContainerSection(_ summary: ContainerSummary) -> some View {
        let runtimeName = summary.runtime?.displayName ?? "容器"
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("容器（\(runtimeName)）")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                switch summary.availability {
                case .ok:
                    HStack(spacing: 6) {
                        if summary.abnormalCount > 0 {
                            Text("异常 \(summary.abnormalCount)")
                                .foregroundStyle(.orange)
                        }
                        Text("运行 \(summary.runningCount)/\(summary.totalCount)")
                            .foregroundStyle(summary.runningCount > 0 ? .green : .secondary)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                case .permissionDenied:
                    Text("无权限访问")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                case .daemonStopped:
                    Text("服务未运行")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                case .error:
                    Text("采集异常")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                case .unavailable:
                    EmptyView()
                }
            }

            if summary.availability == .ok {
                if summary.containers.isEmpty {
                    Text("暂无容器")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    let sorted = sortedSpotlightContainers(summary.containers)
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(sorted) { container in
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(containerDotColor(container))
                                        .frame(width: 5.5, height: 5.5)

                                    Text(container.name)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)

                                    Spacer(minLength: 4)

                                    if container.state.isRunning {
                                        if let cpu = container.cpuPercent, let mem = container.memoryUsedBytes {
                                            Text("\(formatPercent(cpu, decimals: 1)) · \(formatBytes(mem))")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        } else {
                                            Text("运行中")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.green)
                                        }
                                    } else {
                                        Text(container.state.label)
                                            .font(.system(size: 10))
                                            .foregroundStyle(container.state.isAbnormal ? .orange : .secondary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: min(96, CGFloat(sorted.count) * 18 + 2))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func sortedSpotlightContainers(_ list: [ContainerEntry]) -> [ContainerEntry] {
        list.sorted { lhs, rhs in
            let lRank = lhs.isUnhealthy || lhs.state == .restarting ? 0 : (lhs.state.isRunning ? 1 : 2)
            let rRank = rhs.isUnhealthy || rhs.state == .restarting ? 0 : (rhs.state.isRunning ? 1 : 2)
            if lRank != rRank { return lRank < rRank }
            let lCpu = lhs.cpuPercent ?? -1
            let rCpu = rhs.cpuPercent ?? -1
            if lCpu != rCpu { return lCpu > rCpu }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func containerDotColor(_ container: ContainerEntry) -> Color {
        if container.isUnhealthy { return .red }
        switch container.state {
        case .running: return .green
        case .paused: return .yellow
        case .restarting: return .orange
        case .dead: return .red
        case .exited, .created, .unknown: return .secondary
        }
    }
}

// MARK: - Popover Server Row

private struct MenuBarServerRow: View {
    let server: ServerRuntimeState
    let settings: AppSettings
    let isPinned: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        ConnectionStatusDot(state: server.connectionState, size: 7)

                        Text(server.config.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if server.connectionState.isConnected, let snapshot = server.latestSnapshot {
                            HStack(spacing: 7) {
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

                    HStack(spacing: 8) {
                        Text(server.config.displayAddress)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        if server.connectionState.isConnected, let snapshot = server.latestSnapshot {
                            let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
                            let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
                            HStack(spacing: 5) {
                                if snapshot.containers.availability == .ok && snapshot.containers.totalCount > 0 {
                                    HStack(spacing: 2) {
                                        Image(systemName: "shippingbox")
                                            .font(.system(size: 8.5))
                                        Text("\(snapshot.containers.runningCount)/\(snapshot.containers.totalCount)")
                                    }
                                    .foregroundStyle(snapshot.containers.abnormalCount > 0 ? .orange : .secondary)
                                }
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.caption2)
                    .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(isPinned ? "取消置顶" : "置顶到顶部小框（仅可置顶 1 台）")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.07) : Color.clear)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

#Preview("菜单栏弹出面板") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.menubar")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    if let firstID = store.servers.first?.id {
        store.togglePinServer(id: firstID)
    }
    return MenuBarPopoverView(store: store)
}

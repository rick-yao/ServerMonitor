import AppKit

/// Pure AppKit menu bar popover controller (`ZERO SwiftUI`, `ZERO AttributeGraph`).
/// Uses a clean top-to-bottom vertical layout with right-aligned monospaced values and
/// fixed trailing columns so dynamic metric updates never jitter horizontally.
@MainActor
final class AppKitMenuBarPopoverController: NSViewController {
    private let store: MonitorStore
    private let onOpenMainWindow: (UUID?) -> Void
    private let onOpenSettings: () -> Void
    private let onReconnectAll: () -> Void
    private let onReconnectServer: (UUID) -> Void
    private let onTogglePin: (UUID) -> Void
    private let onQuit: () -> Void

    private let popoverWidth: CGFloat = 376
    private let rootStack = NSStackView()
    private let onlineCountLabel = NSTextField(labelWithString: "")
    private let demoBadge = AppKitPillLabel(
        text: "演示",
        textColor: .systemOrange,
        fillColor: NSColor.systemOrange.withAlphaComponent(0.14)
    )
    private let bodyContainer = NSStackView()
    private let reconnectButton = AppKitPointerButton(title: "重连", target: nil, action: nil)

    private struct PopoverRenderDigest: Equatable {
        let serverCount: Int
        let pinnedID: UUID?
        let pinnedName: String?
        let connectionState: ServerConnectionState?
        let lastUpdated: Date?
        let demoMode: Bool
        let speedUnit: SpeedUnit
        let showVirtual: Bool
    }

    private var savedContainerScrollY: CGFloat = 0
    private weak var activeContainerScrollView: NSScrollView?
    private var lastRenderDigest: PopoverRenderDigest?
    private nonisolated(unsafe) var refreshTimer: Timer?

    init(
        store: MonitorStore,
        onOpenMainWindow: @escaping (UUID?) -> Void,
        onOpenSettings: @escaping () -> Void,
        onReconnectAll: @escaping () -> Void,
        onReconnectServer: @escaping (UUID) -> Void,
        onTogglePin: @escaping (UUID) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onReconnectAll = onReconnectAll
        self.onReconnectServer = onReconnectServer
        self.onTogglePin = onTogglePin
        self.onQuit = onQuit
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: 120))
        container.translatesAutoresizingMaskIntoConstraints = false

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: container.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.widthAnchor.constraint(equalToConstant: popoverWidth)
        ])

        rootStack.addArrangedSubview(makeHeaderView())
        rootStack.addArrangedSubview(makeSeparator())

        bodyContainer.orientation = .vertical
        bodyContainer.alignment = .leading
        bodyContainer.spacing = 0
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(bodyContainer)
        bodyContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        rootStack.addArrangedSubview(makeSeparator())
        rootStack.addArrangedSubview(makeFooterView())

        self.view = container
        rebuildContent()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        startLiveRefreshTimer()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopLiveRefreshTimer()
    }

    deinit {
        refreshTimer?.invalidate()
    }

    func startLiveRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildContent()
            }
        }
    }

    func stopLiveRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func rebuildContent(force: Bool = false) {
        let pinnedServer = store.explicitlyPinnedServer
        let digest = PopoverRenderDigest(
            serverCount: store.servers.count,
            pinnedID: pinnedServer?.id,
            pinnedName: pinnedServer?.config.name,
            connectionState: pinnedServer?.connectionState,
            lastUpdated: pinnedServer?.lastUpdated,
            demoMode: store.settings.demoModeEnabled,
            speedUnit: store.settings.speedUnit,
            showVirtual: store.settings.showVirtualNetworkInterfaces
        )
        if !force, digest == lastRenderDigest {
            return
        }
        lastRenderDigest = digest

        if let scroll = activeContainerScrollView {
            savedContainerScrollY = scroll.contentView.bounds.origin.y
        }
        activeContainerScrollView = nil

        if let pinned = pinnedServer {
            onlineCountLabel.stringValue = pinned.connectionState.shortBadgeLabel
            onlineCountLabel.textColor = connectionColor(pinned.connectionState)
        } else {
            onlineCountLabel.stringValue = store.servers.isEmpty ? "0 台主机" : "未置顶"
            onlineCountLabel.textColor = .secondaryLabelColor
        }
        demoBadge.isHidden = !store.settings.demoModeEnabled
        reconnectButton.isEnabled = pinnedServer != nil || !store.servers.isEmpty

        for view in bodyContainer.arrangedSubviews {
            bodyContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if store.servers.isEmpty {
            bodyContainer.addArrangedSubview(makeEmptyStateView())
        } else if let pinned = pinnedServer {
            let content = makePinnedServerBody(for: pinned)
            bodyContainer.addArrangedSubview(content)
            content.widthAnchor.constraint(equalToConstant: popoverWidth).isActive = true
        } else {
            bodyContainer.addArrangedSubview(makeUnpinnedPromptView())
        }

        view.layoutSubtreeIfNeeded()
        if let scroll = activeContainerScrollView, savedContainerScrollY > 0 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: savedContainerScrollY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        let fitting = view.fittingSize
        let targetSize = NSSize(width: popoverWidth, height: max(120, min(720, fitting.height)))
        if abs(preferredContentSize.height - targetSize.height) > 2 || preferredContentSize.width != targetSize.width {
            preferredContentSize = targetSize
        }
    }

    // MARK: - Header & Footer

    private func makeHeaderView() -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        iconView.contentTintColor = .controlAccentColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "ServerMonitor")
        titleLabel.font = AppKitTypography.popoverAppTitle
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let version = AppVersion.current
        let versionLabel = NSTextField(labelWithString: version.shortTag)
        versionLabel.font = AppKitTypography.popoverBadge
        versionLabel.textColor = .tertiaryLabelColor
        versionLabel.toolTip = "版本 \(version.detailedString)"
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        demoBadge.translatesAutoresizingMaskIntoConstraints = false

        onlineCountLabel.font = AppKitTypography.popoverBadge
        onlineCountLabel.textColor = .secondaryLabelColor
        onlineCountLabel.alignment = .right
        onlineCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, titleLabel, versionLabel, demoBadge, NSView(), onlineCountLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: header.topAnchor, constant: 9),
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -9),
            header.widthAnchor.constraint(equalToConstant: popoverWidth)
        ])
        return header
    }

    private func makeFooterView() -> NSView {
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let openBtn = makeToolbarButton(title: "打开主窗口", symbol: "macwindow", action: #selector(handleOpenMainWindow))
        reconnectButton.title = "重连"
        reconnectButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        reconnectButton.imagePosition = .imageLeading
        reconnectButton.bezelStyle = .rounded
        reconnectButton.controlSize = .small
        reconnectButton.font = AppKitTypography.popoverButton
        reconnectButton.target = self
        reconnectButton.action = #selector(handleReconnectPinnedOrAll)

        let settingsBtn = AppKitPointerButton(title: "设置…", target: self, action: #selector(handleOpenSettings))
        settingsBtn.isBordered = false
        settingsBtn.font = AppKitTypography.popoverButton
        settingsBtn.contentTintColor = .labelColor

        let quitBtn = AppKitPointerButton(title: "退出", target: self, action: #selector(handleQuit))
        quitBtn.isBordered = false
        quitBtn.font = AppKitTypography.popoverButton
        quitBtn.contentTintColor = .secondaryLabelColor

        let stack = NSStackView(views: [openBtn, reconnectButton, NSView(), settingsBtn, quitBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        footer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -8),
            footer.widthAnchor.constraint(equalToConstant: popoverWidth)
        ])
        return footer
    }

    private func makeToolbarButton(title: String, symbol: String, action: Selector) -> NSButton {
        let btn = AppKitPointerButton(title: title, target: self, action: action)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        btn.imagePosition = .imageLeading
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.font = AppKitTypography.popoverButton
        return btn
    }

    // MARK: - Empty & Unpinned Views

    private func makeEmptyStateView() -> NSView {
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor

        let label = NSTextField(labelWithString: "暂无已配置的服务器")
        label.font = AppKitTypography.popoverLabel
        label.textColor = .secondaryLabelColor

        let btn = AppKitPointerButton(title: "打开主窗口添加", target: self, action: #selector(handleOpenMainWindow))
        btn.bezelStyle = .rounded
        btn.keyEquivalent = "\r"
        btn.controlSize = .small

        let stack = NSStackView(views: [icon, label, btn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        wrapper.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 24),
            stack.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor),
            stack.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -24),
            wrapper.widthAnchor.constraint(equalToConstant: popoverWidth)
        ])
        return wrapper
    }

    private func makeUnpinnedPromptView() -> NSView {
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor

        let title = NSTextField(labelWithString: "尚未置顶服务器")
        title.font = AppKitTypography.popoverSectionTitle
        title.textColor = .labelColor

        let subtitle = NSTextField(wrappingLabelWithString: "在主窗口中点击任意服务器的图钉图标后，即可在此快速查看该主机的实时状态与容器信息。")
        subtitle.font = AppKitTypography.popoverLabel
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.maximumNumberOfLines = 2

        let btn = AppKitPointerButton(title: "前往主窗口置顶", target: self, action: #selector(handleOpenMainWindow))
        btn.bezelStyle = .rounded
        btn.controlSize = .small

        let stack = NSStackView(views: [icon, title, subtitle, btn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false

        wrapper.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -20),
            wrapper.widthAnchor.constraint(equalToConstant: popoverWidth)
        ])
        return wrapper
    }

    // MARK: - Vertical Zero-Jitter Pinned Server Body (Flat Directly Inside Popover)

    private func makePinnedServerBody(for server: ServerRuntimeState) -> NSView {
        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        // 1. Server Identity Header
        let headerRow = makeSpotlightHeader(for: server)
        contentStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        if let snapshot = server.latestSnapshot {
            // 2. CPU (full-width vertical module)
            let cpuCard = makeFullWidthUsageCard(
                title: "CPU",
                percent: snapshot.cpu.totalPercent,
                detailLabel: "平均负载",
                detailValue: MetricFormatters.formatLoadAverage(snapshot.cpu.load1, snapshot.cpu.load5, snapshot.cpu.load15),
                tint: usageColor(snapshot.cpu.totalPercent)
            )
            contentStack.addArrangedSubview(cpuCard)
            cpuCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 3. Memory (full-width vertical module)
            let memCard = makeFullWidthUsageCard(
                title: "内存",
                percent: snapshot.memory.usedPercent,
                detailLabel: "已用 / 总计",
                detailValue: "\(formatBytes(snapshot.memory.usedBytes)) / \(formatBytes(snapshot.memory.totalBytes))",
                tint: usageColor(snapshot.memory.usedPercent)
            )
            contentStack.addArrangedSubview(memCard)
            memCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 3.5 GPU (only shown when real iGPU/dGPU is detected)
            if snapshot.gpus.hasGPU {
                let gpuCard = makeVerticalGPUCard(summary: snapshot.gpus)
                contentStack.addArrangedSubview(gpuCard)
                gpuCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            }

            // 4. Network & Traffic (vertical right-aligned key-value rows)
            let netCard = makeVerticalNetworkCard(snapshot: snapshot)
            contentStack.addArrangedSubview(netCard)
            netCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 5. Disk & System (vertical right-aligned key-value rows)
            let diskCard = makeVerticalDiskSystemCard(snapshot: snapshot)
            contentStack.addArrangedSubview(diskCard)
            diskCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 6. Containers (vertical fixed-column mini list)
            if snapshot.containers.hasRuntime {
                let containerBox = makeSpotlightContainerSection(snapshot.containers)
                contentStack.addArrangedSubview(containerBox)
                containerBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            }
        } else {
            let statusLabel = NSTextField(wrappingLabelWithString: server.connectionState.errorDetail ?? server.connectionState.statusLabel)
            statusLabel.font = AppKitTypography.popoverLabel
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.maximumNumberOfLines = 2
            contentStack.addArrangedSubview(statusLabel)
        }

        let host = AppKitClickableGlassContentView { [weak self] in
            self?.onOpenMainWindow(server.id)
        }
        host.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: host.topAnchor, constant: 10),
            contentStack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            contentStack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -10)
        ])
        return host
    }

    private func makeSpotlightHeader(for server: ServerRuntimeState) -> NSView {
        let pinIcon = NSImageView()
        pinIcon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pinIcon.contentTintColor = .controlAccentColor

        let dot = AppKitStatusDot(color: connectionColor(server.connectionState), size: 7)

        let nameLabel = NSTextField(labelWithString: server.config.name)
        nameLabel.font = AppKitTypography.popoverHostTitle
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        var trailingViews: [NSView] = []
        if server.config.isLocalHost {
            let localPill = AppKitPillLabel(
                text: "本机直采",
                textColor: .systemTeal,
                fillColor: NSColor.systemTeal.withAlphaComponent(0.14),
                fixedWidth: 66
            )
            trailingViews.append(localPill)
        } else if server.connectionState.isConnected, let latency = server.latestSnapshot?.latencyMs {
            let pill = AppKitPillLabel(
                text: formatLatency(latency),
                textColor: .secondaryLabelColor,
                fillColor: NSColor.labelColor.withAlphaComponent(0.06),
                fixedWidth: 62
            )
            trailingViews.append(pill)
        } else if !server.connectionState.isConnected {
            let retryBtn = AppKitActionButton(symbol: "arrow.clockwise", tint: .labelColor, tooltip: "立即重连") { [weak self] in
                self?.onReconnectServer(server.id)
            }
            trailingViews.append(retryBtn)
        }

        let unpinBtn = AppKitActionButton(symbol: "pin.slash", tint: .secondaryLabelColor, tooltip: "取消置顶") { [weak self] in
            self?.onTogglePin(server.id)
        }
        trailingViews.append(unpinBtn)

        let topRow = NSStackView(views: [pinIcon, dot, nameLabel, NSView()] + trailingViews)
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        var metaParts = [server.config.displayAddress]
        if let info = server.staticInfo {
            metaParts.append(info.coreSummary)
        }
        if let snapshot = server.latestSnapshot {
            metaParts.append("运行 \(formatUptime(snapshot.uptimeSeconds))")
        }
        let metaLabel = NSTextField(wrappingLabelWithString: metaParts.joined(separator: " · "))
        metaLabel.font = AppKitTypography.popoverHostMeta
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.maximumNumberOfLines = 2
        metaLabel.lineBreakMode = .byWordWrapping
        metaLabel.preferredMaxLayoutWidth = popoverWidth - 28

        let wrapper = NSStackView(views: [topRow, metaLabel])
        wrapper.orientation = .vertical
        wrapper.alignment = .leading
        wrapper.spacing = 3
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        topRow.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        metaLabel.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        return wrapper
    }

    private func makeFullWidthUsageCard(
        title: String,
        percent: Double,
        detailLabel: String,
        detailValue: String,
        tint: NSColor
    ) -> NSView {
        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = AppKitTypography.popoverSectionTitle
        titleLbl.textColor = .labelColor

        let pctLbl = NSTextField(labelWithString: formatPercent(percent, decimals: 1))
        pctLbl.font = AppKitTypography.popoverKPI
        pctLbl.textColor = tint
        pctLbl.alignment = .right

        let topRow = NSStackView(views: [titleLbl, NSView(), pctLbl])
        topRow.orientation = .horizontal
        topRow.alignment = .firstBaseline

        let bar = AppKitProgressBar(ratio: min(1, max(0, percent / 100.0)), tint: tint)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 5).isActive = true

        let detailRow = makeKeyValueRow(label: detailLabel, value: detailValue, valueColor: .secondaryLabelColor)

        let stack = NSStackView(views: [topRow, bar, detailRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4.5
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        return box
    }

    private func makeVerticalGPUCard(summary: GPUSummary) -> NSView {
        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 9)
        box.translatesAutoresizingMaskIntoConstraints = false

        var rows: [NSView] = []
        for (idx, device) in summary.devices.enumerated() {
            if idx > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.alphaValue = 0.45
                rows.append(sep)
            }

            let titleText = "GPU · \(device.kind.displayLabel)"
            let titleLbl = NSTextField(labelWithString: titleText)
            titleLbl.font = AppKitTypography.popoverSectionTitle
            titleLbl.textColor = .labelColor

            let pct = device.utilizationPercent
            let tint = pct.map { gpuUsageColor($0) } ?? .secondaryLabelColor
            let pctLbl = NSTextField(labelWithString: pct.map { formatPercent($0, decimals: 1) } ?? "--")
            pctLbl.font = AppKitTypography.popoverKPI
            pctLbl.textColor = tint
            pctLbl.alignment = .right

            let topRow = NSStackView(views: [titleLbl, NSView(), pctLbl])
            topRow.orientation = .horizontal
            topRow.alignment = .firstBaseline
            rows.append(topRow)

            let nameLbl = NSTextField(labelWithString: device.name)
            nameLbl.font = AppKitTypography.popoverHostMeta
            nameLbl.textColor = .secondaryLabelColor
            nameLbl.lineBreakMode = .byTruncatingTail
            rows.append(nameLbl)

            if let pct {
                let bar = AppKitProgressBar(ratio: min(1, max(0, pct / 100.0)), tint: tint)
                bar.translatesAutoresizingMaskIntoConstraints = false
                bar.heightAnchor.constraint(equalToConstant: 5).isActive = true
                rows.append(bar)
            }

            for engine in device.engines.prefix(3) {
                let engRow = makeKeyValueRow(
                    dotColor: engine.id == "vcs" ? .systemPurple : .systemTeal,
                    label: engine.name,
                    value: formatPercent(engine.utilizationPercent, decimals: 1),
                    valueColor: .labelColor
                )
                rows.append(engRow)
            }

            if let used = device.memoryUsedBytes, let total = device.memoryTotalBytes, total > 0 {
                let memRow = makeKeyValueRow(
                    label: device.memoryIsShared ? "共享显存" : "显存",
                    value: "\(formatBytes(used)) / \(formatBytes(total))",
                    valueColor: .secondaryLabelColor
                )
                rows.append(memRow)
            } else if let sharedUsed = device.memoryUsedBytes, sharedUsed > 0 {
                let memRow = makeKeyValueRow(
                    label: "共享显存驻留",
                    value: formatBytes(sharedUsed),
                    valueColor: .secondaryLabelColor
                )
                rows.append(memRow)
            }

            var specParts: [String] = []
            if let clk = device.clockMHz {
                if let maxClk = device.maxClockMHz, maxClk > 0 {
                    specParts.append("\(Int(clk.rounded()))/\(Int(maxClk.rounded())) MHz")
                } else {
                    specParts.append("\(Int(clk.rounded())) MHz")
                }
            }
            if let pwr = device.powerWatts {
                specParts.append("\(MetricFormatters.formatFixed(pwr, decimals: 1)) W")
            }
            if let temp = device.temperatureCelsius {
                specParts.append("\(Int(temp.rounded()))°C")
            }
            if !specParts.isEmpty {
                let specRow = makeKeyValueRow(
                    label: "频率 / 功耗",
                    value: specParts.joined(separator: " · "),
                    valueColor: .secondaryLabelColor
                )
                rows.append(specRow)
            }
        }

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4.5
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7)
        ])
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return box
    }

    private func gpuUsageColor(_ percent: Double) -> NSColor {
        if percent >= 85 { return .systemRed }
        if percent >= 65 { return .systemOrange }
        return .systemTeal
    }

    private func makeVerticalNetworkCard(snapshot: MetricSnapshot) -> NSView {
        let includeVirtual = store.settings.showVirtualNetworkInterfaces
        let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: includeVirtual)
        let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: includeVirtual)
        let bootRx = snapshot.network.totalBootRxBytes(includeVirtual: includeVirtual)
        let bootTx = snapshot.network.totalBootTxBytes(includeVirtual: includeVirtual)

        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let sectionTitle = makeSectionMiniTitle(symbol: "network", text: "网络与流量")
        let rxRow = makeKeyValueRow(
            dotColor: .systemBlue,
            label: "实时下载",
            value: "↓ \(formatSpeed(rx, unit: store.settings.speedUnit))",
            valueColor: .systemBlue,
            valueWeight: .semibold
        )
        let txRow = makeKeyValueRow(
            dotColor: .systemGreen,
            label: "实时上传",
            value: "↑ \(formatSpeed(tx, unit: store.settings.speedUnit))",
            valueColor: .systemGreen,
            valueWeight: .semibold
        )

        let divider = NSBox()
        divider.boxType = .separator
        divider.alphaValue = 0.5

        let trafficRxLabel = snapshot.network.vnstat != nil ? "今日下载 (vnstat)" : "开机累计下载"
        let trafficTxLabel = snapshot.network.vnstat != nil ? "今日上传 (vnstat)" : "开机累计上传"
        let totalRxBytes = snapshot.network.vnstat?.todayRxBytes ?? bootRx
        let totalTxBytes = snapshot.network.vnstat?.todayTxBytes ?? bootTx

        let totalRxRow = makeKeyValueRow(label: trafficRxLabel, value: formatBytes(totalRxBytes), valueColor: .labelColor)
        let totalTxRow = makeKeyValueRow(label: trafficTxLabel, value: formatBytes(totalTxBytes), valueColor: .labelColor)

        let stack = NSStackView(views: [sectionTitle, rxRow, txRow, divider, totalRxRow, totalTxRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            rxRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            txRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            totalRxRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            totalTxRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        return box
    }

    private func makeVerticalDiskSystemCard(snapshot: MetricSnapshot) -> NSView {
        let realMounts = snapshot.filteredDiskMounts(showAll: false)
        let primaryDisk = realMounts.first(where: { $0.mountPoint == "/" })
            ?? realMounts.max(by: { $0.usedPercent < $1.usedPercent })

        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let sectionTitle = makeSectionMiniTitle(symbol: "internaldrive", text: "磁盘与系统")
        var rows: [NSView] = [sectionTitle]

        if let disk = primaryDisk {
            let diskRow = makeKeyValueRow(
                label: "磁盘 (\(disk.mountPoint))",
                value: "\(formatBytes(disk.usedBytes)) / \(formatBytes(disk.totalBytes)) (\(formatPercent(disk.usedPercent, decimals: 0)))",
                valueColor: .labelColor,
                valueWeight: .medium
            )
            rows.append(diskRow)
        }

        let readRow = makeKeyValueRow(
            label: "磁盘读取",
            value: formatSpeed(snapshot.diskIO.readBytesPerSec, unit: .bytesPerSec),
            valueColor: .secondaryLabelColor
        )
        let writeRow = makeKeyValueRow(
            label: "磁盘写入",
            value: formatSpeed(snapshot.diskIO.writeBytesPerSec, unit: .bytesPerSec),
            valueColor: .secondaryLabelColor
        )
        let procRow = makeKeyValueRow(
            label: "进程 / 线程",
            value: "\(formatCount(snapshot.processSummary.totalProcesses)) / \(formatCount(snapshot.processSummary.totalThreads))",
            valueColor: .secondaryLabelColor
        )
        rows.append(contentsOf: [readRow, writeRow, procRow])

        if snapshot.thermal.hasTemperature, let primaryTemp = snapshot.thermal.primaryCelsius {
            var tempParts: [String] = []
            if let cpuT = snapshot.thermal.cpuCelsius {
                tempParts.append("CPU \(formatTemperature(cpuT))")
            }
            if let gpuT = snapshot.thermal.gpuCelsius {
                tempParts.append("GPU \(formatTemperature(gpuT))")
            }
            if let sysT = snapshot.thermal.systemCelsius, tempParts.count < 2 {
                tempParts.append("系统 \(formatTemperature(sysT))")
            }
            if tempParts.isEmpty {
                tempParts.append(formatTemperature(primaryTemp))
            }
            let peak = snapshot.thermal.maxCelsius ?? primaryTemp
            let tempColor: NSColor = peak >= 80 ? .systemRed : (peak >= 65 ? .systemOrange : .systemTeal)
            let tempRow = makeKeyValueRow(
                label: "系统温度",
                value: tempParts.joined(separator: " · "),
                valueColor: tempColor,
                valueWeight: .semibold
            )
            rows.append(tempRow)
        }

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7)
        ])
        for row in rows where row !== sectionTitle {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return box
    }

    private func makeSpotlightContainerSection(_ summary: ContainerSummary) -> NSView {
        let runtimeName = summary.runtime?.displayName ?? "容器"
        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let titleGroup = makeSectionMiniTitle(symbol: "shippingbox", text: "容器（\(runtimeName)）")
        var headerViews: [NSView] = [titleGroup, NSView()]

        switch summary.availability {
        case .ok:
            if summary.abnormalCount > 0 {
                let abn = NSTextField(labelWithString: "异常 \(summary.abnormalCount)")
                abn.font = AppKitTypography.popoverBadge
                abn.textColor = .systemOrange
                headerViews.append(abn)
            }
            let count = NSTextField(labelWithString: "运行 \(summary.runningCount)/\(summary.totalCount)")
            count.font = AppKitTypography.popoverBadge
            count.textColor = summary.runningCount > 0 ? .systemGreen : .secondaryLabelColor
            headerViews.append(count)
        case .permissionDenied:
            let lbl = NSTextField(labelWithString: "无权限访问")
            lbl.font = AppKitTypography.popoverBadge
            lbl.textColor = .systemOrange
            headerViews.append(lbl)
        case .daemonStopped:
            let lbl = NSTextField(labelWithString: "服务未运行")
            lbl.font = AppKitTypography.popoverBadge
            lbl.textColor = .secondaryLabelColor
            headerViews.append(lbl)
        case .error:
            let lbl = NSTextField(labelWithString: "采集异常")
            lbl.font = AppKitTypography.popoverBadge
            lbl.textColor = .systemOrange
            headerViews.append(lbl)
        case .unavailable:
            break
        }

        let headerRow = NSStackView(views: headerViews)
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6

        let mainStack = NSStackView(views: [headerRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 5
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        if summary.availability == .ok {
            if summary.containers.isEmpty {
                let empty = NSTextField(labelWithString: "暂无容器")
                empty.font = AppKitTypography.popoverLabel
                empty.textColor = .tertiaryLabelColor
                mainStack.addArrangedSubview(empty)
            } else {
                let sorted = summary.containers.sorted { lhs, rhs in
                    let lRank = (lhs.isUnhealthy || lhs.state == .restarting) ? 0 : (lhs.state.isRunning ? 1 : 2)
                    let rRank = (rhs.isUnhealthy || rhs.state == .restarting) ? 0 : (rhs.state.isRunning ? 1 : 2)
                    if lRank != rRank { return lRank < rRank }
                    let lCpu = lhs.cpuPercent ?? -1
                    let rCpu = rhs.cpuPercent ?? -1
                    if lCpu != rCpu { return lCpu > rCpu }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }

                let listStack = NSStackView()
                listStack.orientation = .vertical
                listStack.alignment = .leading
                listStack.spacing = 3.5
                listStack.translatesAutoresizingMaskIntoConstraints = false

                for container in sorted {
                    let row = makeContainerMiniRow(container)
                    listStack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
                }

                let maxVisibleRows = 5
                if sorted.count > maxVisibleRows {
                    let scroll = NSScrollView()
                    scroll.drawsBackground = false
                    scroll.hasVerticalScroller = true
                    scroll.autohidesScrollers = true
                    scroll.borderType = .noBorder
                    scroll.translatesAutoresizingMaskIntoConstraints = false

                    let docView = FlippedContainerView()
                    docView.translatesAutoresizingMaskIntoConstraints = false
                    docView.addSubview(listStack)
                    scroll.documentView = docView

                    NSLayoutConstraint.activate([
                        listStack.topAnchor.constraint(equalTo: docView.topAnchor),
                        listStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
                        listStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
                        listStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
                        docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                        scroll.heightAnchor.constraint(equalToConstant: 100)
                    ])
                    activeContainerScrollView = scroll
                    mainStack.addArrangedSubview(scroll)
                    scroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
                } else {
                    mainStack.addArrangedSubview(listStack)
                    listStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
                }
            }
        }

        box.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            mainStack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            mainStack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            mainStack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
        return box
    }

    private func makeContainerMiniRow(_ container: ContainerEntry) -> NSView {
        let dot = AppKitStatusDot(color: containerDotColor(container), size: 5.5)

        let name = NSTextField(labelWithString: container.name)
        name.font = AppKitTypography.popoverRowPrimary
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var rowViews: [NSView] = [dot, name]
        if let health = container.healthBadge {
            let (badgeText, badgeColor): (String, NSColor) = switch health {
            case "healthy":
                ("健康", .systemGreen)
            case "unhealthy":
                ("异常", .systemRed)
            default:
                ("启动中", .systemOrange)
            }
            let badge = AppKitPillLabel(
                text: badgeText,
                textColor: badgeColor,
                fillColor: badgeColor.withAlphaComponent(0.13)
            )
            badge.setContentCompressionResistancePriority(.required, for: .horizontal)
            badge.setContentHuggingPriority(.required, for: .horizontal)
            rowViews.append(badge)
        }

        // Fixed-width right-aligned trailing columns so numbers never shift horizontally!
        let cpuLabel = NSTextField(labelWithString: "")
        cpuLabel.font = AppKitTypography.popoverRowMetric
        cpuLabel.alignment = .right
        cpuLabel.translatesAutoresizingMaskIntoConstraints = false
        cpuLabel.widthAnchor.constraint(equalToConstant: 56).isActive = true

        let memLabel = NSTextField(labelWithString: "")
        memLabel.font = AppKitTypography.popoverRowMetric
        memLabel.alignment = .right
        memLabel.translatesAutoresizingMaskIntoConstraints = false
        memLabel.widthAnchor.constraint(equalToConstant: 74).isActive = true

        if container.state.isRunning {
            if let cpu = container.cpuPercent {
                cpuLabel.stringValue = formatPercent(cpu, decimals: 1)
                cpuLabel.textColor = .secondaryLabelColor
            } else {
                cpuLabel.stringValue = "--"
                cpuLabel.textColor = .tertiaryLabelColor
            }
            if let mem = container.memoryUsedBytes {
                memLabel.stringValue = formatBytes(mem)
                memLabel.textColor = .secondaryLabelColor
            } else {
                memLabel.stringValue = "运行中"
                memLabel.textColor = .systemGreen
            }
        } else {
            cpuLabel.stringValue = ""
            memLabel.stringValue = container.state.label
            memLabel.textColor = container.state.isAbnormal ? .systemOrange : .secondaryLabelColor
        }

        rowViews.append(contentsOf: [NSView(), cpuLabel, memLabel])
        let row = NSStackView(views: rowViews)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    // MARK: - Shared Vertical Row Builders

    private func makeSectionMiniTitle(symbol: String, text: String) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        icon.contentTintColor = .controlAccentColor

        let label = NSTextField(labelWithString: text)
        label.font = AppKitTypography.popoverSectionTitle
        label.textColor = .labelColor

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        return row
    }

    private func makeKeyValueRow(
        dotColor: NSColor? = nil,
        label: String,
        value: String,
        valueColor: NSColor,
        valueWeight: NSFont.Weight = .medium
    ) -> NSView {
        var views: [NSView] = []
        if let dotColor {
            views.append(AppKitStatusDot(color: dotColor, size: 5.5))
        }

        let keyLabel = NSTextField(labelWithString: label)
        keyLabel.font = AppKitTypography.popoverLabel
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.lineBreakMode = .byTruncatingTail
        views.append(keyLabel)

        views.append(NSView())

        let valLabel = NSTextField(labelWithString: value)
        valLabel.font = valueWeight == .semibold ? AppKitTypography.popoverValueStrong : AppKitTypography.popoverValue
        valLabel.textColor = valueColor
        valLabel.alignment = .right
        valLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(valLabel)

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    // MARK: - Actions & Styling

    @objc private func handleOpenMainWindow() {
        onOpenMainWindow(nil)
    }

    @objc private func handleReconnectPinnedOrAll() {
        if let pinned = store.explicitlyPinnedServer {
            onReconnectServer(pinned.id)
        } else {
            onReconnectAll()
        }
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleQuit() {
        onQuit()
    }

    private func makeSeparator() -> NSView {
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalToConstant: popoverWidth).isActive = true
        return sep
    }

    private func usageColor(_ percent: Double) -> NSColor {
        if percent >= 85 { return .systemRed }
        if percent >= 65 { return .systemOrange }
        return .systemBlue
    }

    private func connectionColor(_ state: ServerConnectionState) -> NSColor {
        switch state {
        case .connected: return .systemGreen
        case .connecting, .reconnecting: return .systemOrange
        case .awaitingHostKey: return .systemYellow
        case .failed: return .systemRed
        case .disconnected: return .secondaryLabelColor
        }
    }

    private func containerDotColor(_ container: ContainerEntry) -> NSColor {
        if container.isUnhealthy { return .systemRed }
        switch container.state {
        case .running: return .systemGreen
        case .paused: return .systemYellow
        case .restarting: return .systemOrange
        case .dead: return .systemRed
        case .exited, .created, .unknown: return .secondaryLabelColor
        }
    }
}

// MARK: - Lightweight AppKit Primitives

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

private final class AppKitClickableGlassContentView: NSView {
    private let onClick: () -> Void

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick()
        }
    }
}

private final class AppKitSurfaceView: NSView {
    private let fillColor: NSColor
    private let cornerRadius: CGFloat

    init(fillColor: NSColor, cornerRadius: CGFloat) {
        self.fillColor = fillColor
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = fillColor.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }
}

private final class AppKitStatusDot: NSView {
    private let color: NSColor
    private let dotSize: CGFloat

    init(color: NSColor, size: CGFloat) {
        self.color = color
        self.dotSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = dotSize * 0.5
    }
}

private final class AppKitPillLabel: NSView {
    private let fillColor: NSColor
    private let label: NSTextField

    init(text: String, textColor: NSColor, fillColor: NSColor, fixedWidth: CGFloat? = nil) {
        self.fillColor = fillColor
        self.label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        label.font = AppKitTypography.popoverBadge
        label.textColor = textColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
        if let fixedWidth {
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: fixedWidth).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = fillColor.cgColor
        layer?.cornerRadius = bounds.height * 0.5
    }
}

private final class AppKitProgressBar: NSView {
    private let ratio: CGFloat
    private let tint: NSColor

    init(ratio: Double, tint: NSColor) {
        self.ratio = CGFloat(min(1.0, max(0.0, ratio)))
        self.tint = tint
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: bounds.height * 0.5, yRadius: bounds.height * 0.5)
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        trackPath.fill()

        if ratio > 0.002 {
            let fillWidth = max(bounds.height, bounds.width * ratio)
            let fillRect = NSRect(x: 0, y: 0, width: fillWidth, height: bounds.height)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: bounds.height * 0.5, yRadius: bounds.height * 0.5)
            tint.setFill()
            fillPath.fill()
        }
    }
}

private final class AppKitPointerButton: NSButton {
    override func resetCursorRects() {
        discardCursorRects()
        guard isEnabled else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

private final class AppKitActionButton: NSButton {
    private let onAction: () -> Void

    init(symbol: String, tint: NSColor, tooltip: String, onAction: @escaping () -> Void) {
        self.onAction = onAction
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .regular))
        contentTintColor = tint
        isBordered = false
        toolTip = tooltip
        target = self
        action = #selector(handlePress)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        discardCursorRects()
        guard isEnabled else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func handlePress() {
        onAction()
    }
}

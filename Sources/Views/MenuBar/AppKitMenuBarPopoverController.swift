import AppKit

/// Pure AppKit menu bar popover controller (`ZERO SwiftUI`, `ZERO AttributeGraph`).
/// Keeps the resident menu bar agent process at ~12–16 MB RAM even after repeated popover opens/closes.
@MainActor
final class AppKitMenuBarPopoverController: NSViewController {
    private let store: MonitorStore
    private let onOpenMainWindow: (UUID?) -> Void
    private let onOpenSettings: () -> Void
    private let onReconnectAll: () -> Void
    private let onReconnectServer: (UUID) -> Void
    private let onTogglePin: (UUID) -> Void
    private let onQuit: () -> Void

    private let popoverWidth: CGFloat = 360
    private let rootStack = NSStackView()
    private let onlineCountLabel = NSTextField(labelWithString: "")
    private let demoBadge = AppKitPillLabel(text: "演示", textColor: .systemOrange, fillColor: NSColor.systemOrange.withAlphaComponent(0.14))
    private let bodyContainer = NSStackView()
    private let reconnectAllButton = NSButton(title: "全部重连", target: nil, action: nil)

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
        let container = NSView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: 100))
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

    func rebuildContent() {
        let pinnedServer = store.explicitlyPinnedServer
        if let pinned = pinnedServer {
            onlineCountLabel.stringValue = pinned.connectionState.shortBadgeLabel
            onlineCountLabel.textColor = connectionColor(pinned.connectionState)
        } else {
            onlineCountLabel.stringValue = store.servers.isEmpty ? "0 台主机" : "未置顶"
            onlineCountLabel.textColor = .secondaryLabelColor
        }
        demoBadge.isHidden = !store.settings.demoModeEnabled
        reconnectAllButton.isEnabled = pinnedServer != nil || !store.servers.isEmpty

        for view in bodyContainer.arrangedSubviews {
            bodyContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if store.servers.isEmpty {
            bodyContainer.addArrangedSubview(makeEmptyStateView())
        } else if let pinned = pinnedServer {
            let cardWrapper = NSView()
            cardWrapper.translatesAutoresizingMaskIntoConstraints = false
            let card = makePinnedSpotlightCard(for: pinned)
            cardWrapper.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: cardWrapper.topAnchor, constant: 10),
                card.leadingAnchor.constraint(equalTo: cardWrapper.leadingAnchor, constant: 10),
                card.trailingAnchor.constraint(equalTo: cardWrapper.trailingAnchor, constant: -10),
                card.bottomAnchor.constraint(equalTo: cardWrapper.bottomAnchor, constant: -10),
                cardWrapper.widthAnchor.constraint(equalToConstant: popoverWidth)
            ])
            bodyContainer.addArrangedSubview(cardWrapper)
        } else {
            bodyContainer.addArrangedSubview(makeUnpinnedPromptView())
        }

        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        let targetSize = NSSize(width: popoverWidth, height: max(120, min(520, fitting.height)))
        if abs(preferredContentSize.height - targetSize.height) > 1 || preferredContentSize.width != targetSize.width {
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
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        demoBadge.translatesAutoresizingMaskIntoConstraints = false

        onlineCountLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        onlineCountLabel.textColor = .secondaryLabelColor
        onlineCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, titleLabel, demoBadge, NSView(), onlineCountLabel])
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
        reconnectAllButton.title = "重连"
        reconnectAllButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        reconnectAllButton.imagePosition = .imageLeading
        reconnectAllButton.bezelStyle = .rounded
        reconnectAllButton.controlSize = .small
        reconnectAllButton.font = .systemFont(ofSize: 11, weight: .medium)
        reconnectAllButton.target = self
        reconnectAllButton.action = #selector(handleReconnectPinnedOrAll)

        let settingsBtn = NSButton(title: "设置…", target: self, action: #selector(handleOpenSettings))
        settingsBtn.isBordered = false
        settingsBtn.font = .systemFont(ofSize: 11)
        settingsBtn.contentTintColor = .labelColor

        let quitBtn = NSButton(title: "退出", target: self, action: #selector(handleQuit))
        quitBtn.isBordered = false
        quitBtn.font = .systemFont(ofSize: 11)
        quitBtn.contentTintColor = .secondaryLabelColor

        let stack = NSStackView(views: [openBtn, reconnectAllButton, NSView(), settingsBtn, quitBtn])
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
        let btn = NSButton(title: title, target: self, action: action)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        btn.imagePosition = .imageLeading
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.font = .systemFont(ofSize: 11, weight: .medium)
        return btn
    }

    // MARK: - Empty & Hint Views

    private func makeEmptyStateView() -> NSView {
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor

        let label = NSTextField(labelWithString: "暂无已配置的服务器")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor

        let btn = NSButton(title: "打开主窗口添加", target: self, action: #selector(handleOpenMainWindow))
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
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = .labelColor

        let subtitle = NSTextField(wrappingLabelWithString: "在主窗口中点击任意服务器的图钉图标后，即可在此快速查看该主机的实时状态与容器信息。")
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.maximumNumberOfLines = 2

        let btn = NSButton(title: "前往主窗口置顶", target: self, action: #selector(handleOpenMainWindow))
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

    // MARK: - Pinned Server Spotlight Card

    private func makePinnedSpotlightCard(for server: ServerRuntimeState) -> NSView {
        let card = AppKitHoverCardView(
            normalFill: NSColor.controlAccentColor.withAlphaComponent(0.07),
            hoverFill: NSColor.controlAccentColor.withAlphaComponent(0.11),
            normalBorder: NSColor.controlAccentColor.withAlphaComponent(0.25),
            hoverBorder: NSColor.controlAccentColor.withAlphaComponent(0.45),
            cornerRadius: 10,
            onClick: { [weak self] in
                self?.onOpenMainWindow(server.id)
            }
        )
        card.translatesAutoresizingMaskIntoConstraints = false

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            contentStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            contentStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])

        // 1. Header row
        let headerRow = makeSpotlightHeader(for: server)
        contentStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        if let snapshot = server.latestSnapshot {
            // 2. CPU + Memory 2-column bars
            let metricsRow = NSStackView()
            metricsRow.orientation = .horizontal
            metricsRow.distribution = .fillEqually
            metricsRow.spacing = 8
            metricsRow.translatesAutoresizingMaskIntoConstraints = false

            let cpuTile = makeProgressTile(
                title: "CPU",
                percent: snapshot.cpu.totalPercent,
                detail: "Load \(MetricFormatters.formatFixed(snapshot.cpu.load1, decimals: 2)) / \(MetricFormatters.formatFixed(snapshot.cpu.load5, decimals: 2))",
                tint: usageColor(snapshot.cpu.totalPercent)
            )
            let memTile = makeProgressTile(
                title: "内存",
                percent: snapshot.memory.usedPercent,
                detail: "\(formatBytes(snapshot.memory.usedBytes)) / \(formatBytes(snapshot.memory.totalBytes))",
                tint: usageColor(snapshot.memory.usedPercent)
            )
            metricsRow.addArrangedSubview(cpuTile)
            metricsRow.addArrangedSubview(memTile)
            contentStack.addArrangedSubview(metricsRow)
            metricsRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 3. Network speed + traffic strip
            let netTile = makeSpotlightNetworkTile(snapshot: snapshot)
            contentStack.addArrangedSubview(netTile)
            netTile.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 4. Disk + I/O + Threads strip
            let diskStrip = makeSpotlightDiskStrip(snapshot: snapshot)
            contentStack.addArrangedSubview(diskStrip)
            diskStrip.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

            // 5. Containers section (only when runtime detected)
            if snapshot.containers.hasRuntime {
                let containerBox = makeSpotlightContainerSection(snapshot.containers)
                contentStack.addArrangedSubview(containerBox)
                containerBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            }
        } else {
            let statusLabel = NSTextField(wrappingLabelWithString: server.connectionState.errorDetail ?? server.connectionState.statusLabel)
            statusLabel.font = .systemFont(ofSize: 11)
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.maximumNumberOfLines = 2
            contentStack.addArrangedSubview(statusLabel)
        }

        return card
    }

    private func makeSpotlightHeader(for server: ServerRuntimeState) -> NSView {
        let pinIcon = NSImageView()
        pinIcon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pinIcon.contentTintColor = .controlAccentColor

        let dot = AppKitStatusDot(color: connectionColor(server.connectionState), size: 7)

        let nameLabel = NSTextField(labelWithString: server.config.name)
        nameLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail

        let titleTop = NSStackView(views: [nameLabel])
        titleTop.orientation = .horizontal
        titleTop.spacing = 5
        if let info = server.staticInfo {
            let coreLabel = NSTextField(labelWithString: info.coreSummary)
            coreLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            coreLabel.textColor = .secondaryLabelColor
            titleTop.addArrangedSubview(coreLabel)
        }

        var subtitleText = server.config.displayAddress
        if let snapshot = server.latestSnapshot {
            subtitleText += " · 运行 \(formatUptime(snapshot.uptimeSeconds))"
        }
        let subtitleLabel = NSTextField(labelWithString: subtitleText)
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        let titleCol = NSStackView(views: [titleTop, subtitleLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1

        var trailingViews: [NSView] = []
        if server.connectionState.isConnected, let latency = server.latestSnapshot?.latencyMs {
            let pill = AppKitPillLabel(
                text: formatLatency(latency),
                textColor: .secondaryLabelColor,
                fillColor: NSColor.labelColor.withAlphaComponent(0.06)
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

        let row = NSStackView(views: [pinIcon, dot, titleCol, NSView()] + trailingViews)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeProgressTile(title: String, percent: Double, detail: String, tint: NSColor) -> NSView {
        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 10)
        titleLabel.textColor = .secondaryLabelColor

        let pctLabel = NSTextField(labelWithString: formatPercent(percent, decimals: 1))
        pctLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        pctLabel.textColor = tint

        let topRow = NSStackView(views: [titleLabel, NSView(), pctLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .firstBaseline

        let bar = AppKitProgressBar(ratio: min(1, max(0, percent / 100.0)), tint: tint)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 5).isActive = true

        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [topRow, bar, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        return box
    }

    private func makeSpotlightNetworkTile(snapshot: MetricSnapshot) -> NSView {
        let includeVirtual = store.settings.showVirtualNetworkInterfaces
        let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: includeVirtual)
        let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: includeVirtual)
        let bootRx = snapshot.network.totalBootRxBytes(includeVirtual: includeVirtual)
        let bootTx = snapshot.network.totalBootTxBytes(includeVirtual: includeVirtual)

        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let leftTitle = NSTextField(labelWithString: "实时网速")
        leftTitle.font = .systemFont(ofSize: 9.5)
        leftTitle.textColor = .secondaryLabelColor

        let speedAttr = NSMutableAttributedString()
        let speedFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        speedAttr.append(NSAttributedString(string: "↓\(formatSpeed(rx, unit: store.settings.speedUnit))  ", attributes: [.font: speedFont, .foregroundColor: NSColor.systemBlue]))
        speedAttr.append(NSAttributedString(string: "↑\(formatSpeed(tx, unit: store.settings.speedUnit))", attributes: [.font: speedFont, .foregroundColor: NSColor.systemGreen]))
        let speedLabel = NSTextField(labelWithAttributedString: speedAttr)
        speedLabel.lineBreakMode = .byTruncatingTail

        let leftCol = NSStackView(views: [leftTitle, speedLabel])
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = 2

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let rightTitle = NSTextField(labelWithString: snapshot.network.vnstat != nil ? "今日流量 (vnstat)" : "开机累计流量")
        rightTitle.font = .systemFont(ofSize: 9.5)
        rightTitle.textColor = .secondaryLabelColor

        let trafficText: String
        if let vn = snapshot.network.vnstat {
            trafficText = "↓\(formatBytes(vn.todayRxBytes)) ↑\(formatBytes(vn.todayTxBytes))"
        } else {
            trafficText = "↓\(formatBytes(bootRx)) ↑\(formatBytes(bootTx))"
        }
        let trafficLabel = NSTextField(labelWithString: trafficText)
        trafficLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        trafficLabel.textColor = .labelColor
        trafficLabel.lineBreakMode = .byTruncatingTail

        let rightCol = NSStackView(views: [rightTitle, trafficLabel])
        rightCol.orientation = .vertical
        rightCol.alignment = .leading
        rightCol.spacing = 2

        let row = NSStackView(views: [leftCol, divider, rightCol])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            leftCol.widthAnchor.constraint(equalTo: rightCol.widthAnchor)
        ])
        return box
    }

    private func makeSpotlightDiskStrip(snapshot: MetricSnapshot) -> NSView {
        let realMounts = snapshot.filteredDiskMounts(showAll: false)
        let primaryDisk = realMounts.first(where: { $0.mountPoint == "/" })
            ?? realMounts.max(by: { $0.usedPercent < $1.usedPercent })

        var views: [NSView] = []
        if let disk = primaryDisk {
            let diskIcon = NSImageView()
            diskIcon.image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .regular))
            diskIcon.contentTintColor = .secondaryLabelColor

            let diskLabel = NSTextField(labelWithString: "\(disk.mountPoint) \(formatPercent(disk.usedPercent, decimals: 0))")
            diskLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            diskLabel.textColor = .labelColor
            diskLabel.toolTip = "\(disk.mountPoint): \(formatBytes(disk.usedBytes)) / \(formatBytes(disk.totalBytes))"

            let diskGroup = NSStackView(views: [diskIcon, diskLabel])
            diskGroup.orientation = .horizontal
            diskGroup.spacing = 3
            views.append(diskGroup)
        }

        let ioLabel = NSTextField(
            labelWithString: "I/O 读\(formatSpeed(snapshot.diskIO.readBytesPerSec, unit: .bytesPerSec)) 写\(formatSpeed(snapshot.diskIO.writeBytesPerSec, unit: .bytesPerSec))"
        )
        ioLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        ioLabel.textColor = .secondaryLabelColor
        ioLabel.lineBreakMode = .byTruncatingTail
        views.append(ioLabel)

        views.append(NSView())

        let threadLabel = NSTextField(labelWithString: "线程 \(formatCount(snapshot.processSummary.totalThreads))")
        threadLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        threadLabel.textColor = .secondaryLabelColor
        views.append(threadLabel)

        let strip = NSStackView(views: views)
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.spacing = 8
        strip.translatesAutoresizingMaskIntoConstraints = false
        return strip
    }

    private func makeSpotlightContainerSection(_ summary: ContainerSummary) -> NSView {
        let runtimeName = summary.runtime?.displayName ?? "容器"
        let box = AppKitSurfaceView(fillColor: NSColor.labelColor.withAlphaComponent(0.035), cornerRadius: 7)
        box.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor

        let title = NSTextField(labelWithString: "容器（\(runtimeName)）")
        title.font = .systemFont(ofSize: 10, weight: .semibold)
        title.textColor = .secondaryLabelColor

        var headerViews: [NSView] = [icon, title, NSView()]
        switch summary.availability {
        case .ok:
            if summary.abnormalCount > 0 {
                let abn = NSTextField(labelWithString: "异常 \(summary.abnormalCount)")
                abn.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                abn.textColor = .systemOrange
                headerViews.append(abn)
            }
            let count = NSTextField(labelWithString: "运行 \(summary.runningCount)/\(summary.totalCount)")
            count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            count.textColor = summary.runningCount > 0 ? .systemGreen : .secondaryLabelColor
            headerViews.append(count)
        case .permissionDenied:
            let lbl = NSTextField(labelWithString: "无权限访问")
            lbl.font = .systemFont(ofSize: 10, weight: .medium)
            lbl.textColor = .systemOrange
            headerViews.append(lbl)
        case .daemonStopped:
            let lbl = NSTextField(labelWithString: "服务未运行")
            lbl.font = .systemFont(ofSize: 10, weight: .medium)
            lbl.textColor = .secondaryLabelColor
            headerViews.append(lbl)
        case .error:
            let lbl = NSTextField(labelWithString: "采集异常")
            lbl.font = .systemFont(ofSize: 10, weight: .medium)
            lbl.textColor = .systemOrange
            headerViews.append(lbl)
        case .unavailable:
            break
        }

        let headerRow = NSStackView(views: headerViews)
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 5

        let mainStack = NSStackView(views: [headerRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 5
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        if summary.availability == .ok {
            if summary.containers.isEmpty {
                let empty = NSTextField(labelWithString: "暂无容器")
                empty.font = .systemFont(ofSize: 10)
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
                listStack.spacing = 3
                listStack.translatesAutoresizingMaskIntoConstraints = false

                for container in sorted {
                    let row = makeContainerMiniRow(container)
                    listStack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
                }

                let scrollHeight = min(96, CGFloat(sorted.count) * 18 + 2)
                if sorted.count > 5 {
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
                        scroll.heightAnchor.constraint(equalToConstant: scrollHeight)
                    ])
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
            mainStack.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            mainStack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            mainStack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            mainStack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
        return box
    }

    private func makeContainerMiniRow(_ container: ContainerEntry) -> NSView {
        let dot = AppKitStatusDot(color: containerDotColor(container), size: 5.5)

        let name = NSTextField(labelWithString: container.name)
        name.font = .systemFont(ofSize: 10.5, weight: .medium)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail

        let trailingText: String
        let trailingColor: NSColor
        if container.state.isRunning {
            if let cpu = container.cpuPercent, let mem = container.memoryUsedBytes {
                trailingText = "\(formatPercent(cpu, decimals: 1)) · \(formatBytes(mem))"
                trailingColor = .secondaryLabelColor
            } else {
                trailingText = "运行中"
                trailingColor = .systemGreen
            }
        } else {
            trailingText = container.state.label
            trailingColor = container.state.isAbnormal ? .systemOrange : .secondaryLabelColor
        }

        let metric = NSTextField(labelWithString: trailingText)
        metric.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        metric.textColor = trailingColor
        metric.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [dot, name, NSView(), metric])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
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

    init(text: String, textColor: NSColor, fillColor: NSColor) {
        self.fillColor = fillColor
        self.label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        label.textColor = textColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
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

    @objc private func handlePress() {
        onAction()
    }
}

private final class AppKitHoverCardView: NSView {
    private let normalFill: NSColor
    private let hoverFill: NSColor
    private let normalBorder: NSColor
    private let hoverBorder: NSColor
    private let cornerRadius: CGFloat
    private let onClick: () -> Void
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    init(
        normalFill: NSColor,
        hoverFill: NSColor,
        normalBorder: NSColor,
        hoverBorder: NSColor,
        cornerRadius: CGFloat,
        onClick: @escaping () -> Void
    ) {
        self.normalFill = normalFill
        self.hoverFill = hoverFill
        self.normalBorder = normalBorder
        self.hoverBorder = hoverBorder
        self.cornerRadius = cornerRadius
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick()
        }
    }

    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = (isHovering ? hoverFill : normalFill).cgColor
        if normalBorder != .clear || hoverBorder != .clear {
            layer?.borderWidth = 1
            layer?.borderColor = (isHovering ? hoverBorder : normalBorder).cgColor
        } else {
            layer?.borderWidth = 0
        }
    }
}

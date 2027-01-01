import ServerMonitorCore
import UIKit

/// Segment 1 of Server Detail: System Info, CPU (+ chart + collapsible per-core grid),
/// Memory & Swap (+ chart), Network (+ dual Rx/Tx chart + interfaces + vnstat), Disk + I/O, and GPU.
///
/// Performance-critical design: 100% view-pool reuse for dynamic sections (per-core bars,
/// network interfaces, disk mounts, GPU device cards) — zero `removeFromSuperview()` / constraint
/// rebuild churn on live 1s/2s ticks.
final class ServerOverviewDashboardView: UIView {
    var onReconnectTapped: (() -> Void)?

    private let stack = UIStackView()

    // Status Banner
    private let bannerCard = UIView()
    private let bannerDot = UIView()
    private let bannerTitleLabel = UILabel()
    private let bannerDetailLabel = UILabel()
    private let bannerRetryButton = UIButton(type: .system)

    // System Card
    private let systemCard = MetricCardView(title: "系统信息", systemImage: "desktopcomputer", accentColor: .systemBlue)
    private let hostRow = KeyValueRowView(key: "主机", monospacedValue: true)
    private let osRow = KeyValueRowView(key: "系统")
    private let kernelRow = KeyValueRowView(key: "内核", monospacedValue: true)
    private let cpuModelRow = KeyValueRowView(key: "处理器")
    private let uptimeRow = KeyValueRowView(key: "运行时长", monospacedValue: true)
    private let latencyRow = KeyValueRowView(key: "SSH 延迟", monospacedValue: true)
    private let systemTempRow = KeyValueRowView(key: "系统温度", monospacedValue: true)
    private let ipRow = KeyValueRowView(key: "内网 IP", monospacedValue: true)
    private var lastStaticInfo: StaticSystemInfo?
    private var lastHostAddress: String = ""
    private var lastUptimeMinute: Int = -1
    private var lastLatencyTenth: Int = Int.min

    // CPU Card
    private let cpuCard = MetricCardView(title: "CPU", systemImage: "cpu", accentColor: Theme.cpu)
    private let cpuHeroLabel = UILabel()
    private let cpuSubLabel = UILabel()
    private let cpuChart = LiveAreaChartView()
    private let cpuBreakdownRow = KeyValueRowView(key: "负载 (1/5/15m)", monospacedValue: true)
    private let cpuTempRow = KeyValueRowView(key: "CPU 温度", monospacedValue: true)
    private let coresToggleButton = UIButton(type: .system)
    private let coresGridStack = UIStackView()
    private var isPerCoreExpanded = false
    private var lastCoreUsage: [CoreUsage] = []
    private var lastToggleCoreCount: Int = -1
    private var lastToggleExpandedState: Bool = false
    // Reusable per-core pool
    private var coreRowStacks: [UIStackView] = []
    private var coreBarPool: [MetricProgressBarView] = []
    private var builtCoreCount: Int = 0

    // Memory Card
    private let memCard = MetricCardView(title: "内存与 Swap", systemImage: "memorychip", accentColor: Theme.memory)
    private let memProgress = MetricProgressBarView(title: "物理内存", barHeight: 7)
    private let memChart = LiveAreaChartView()
    private let memAvailableRow = KeyValueRowView(key: "可用 / 缓存 / 缓冲", monospacedValue: true)
    private let swapProgress = MetricProgressBarView(title: "Swap 交换分区", barHeight: 6)

    // Network Card
    private let netCard = MetricCardView(title: "网络流量", systemImage: "network", accentColor: Theme.networkRx)
    private let netSpeedRow = UIStackView()
    private let rxBigLabel = UILabel()
    private let txBigLabel = UILabel()
    private let netChart = LiveAreaChartView()
    private let netTotalsRow = KeyValueRowView(key: "开机累计 (↓ / ↑)", monospacedValue: true)
    private let vnstatRow = KeyValueRowView(key: "vnstat (今日 / 本月)", monospacedValue: true)
    private let interfacesStack = UIStackView()
    private var interfaceRowPool: [KeyValueRowView] = []

    // Disk Card
    private let diskCard = MetricCardView(title: "磁盘与 I/O", systemImage: "internaldrive", accentColor: Theme.disk)
    private let diskIORow = KeyValueRowView(key: "实时吞吐 (读 / 写)", monospacedValue: true)
    private let diskTempRow = KeyValueRowView(key: "硬盘温度", monospacedValue: true)
    private let mountsStack = UIStackView()
    private let emptyMountsLabel = UILabel()
    private var mountBarPool: [MetricProgressBarView] = []

    // Thermal Card
    private let thermalCard = MetricCardView(title: "温度传感器", systemImage: "thermometer.medium", accentColor: Theme.thermal)
    private let thermalStack = UIStackView()
    private var thermalBarPool: [MetricProgressBarView] = []

    // GPU Card
    private let gpuCard = MetricCardView(title: "GPU", systemImage: "gpu", accentColor: Theme.gpu)
    private let gpuStack = UIStackView()
    private var gpuDevicePool: [GPUDeviceBlockView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupLayout() {
        stack.axis = .vertical
        stack.spacing = Theme.cardSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.pagePadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.pagePadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)
        ])

        setupBannerCard()
        setupSystemCard()
        setupCPUCard()
        setupMemoryCard()
        setupNetworkCard()
        setupDiskCard()
        setupThermalCard()
        setupGPUCard()

        [bannerCard, systemCard, cpuCard, memCard, netCard, diskCard, thermalCard, gpuCard].forEach {
            stack.addArrangedSubview($0)
        }
        thermalCard.isHidden = true
        gpuCard.isHidden = true
    }

    private func setupBannerCard() {
        bannerCard.applyCardChrome()
        bannerCard.isHidden = true

        bannerDot.layer.cornerRadius = 4.5
        bannerDot.translatesAutoresizingMaskIntoConstraints = false

        bannerTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        bannerTitleLabel.textColor = .label

        bannerDetailLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        bannerDetailLabel.textColor = .secondaryLabel
        bannerDetailLabel.numberOfLines = 0

        var btnCfg = UIButton.Configuration.tinted()
        btnCfg.title = "重连"
        btnCfg.cornerStyle = .capsule
        btnCfg.buttonSize = .small
        bannerRetryButton.configuration = btnCfg
        bannerRetryButton.addTarget(self, action: #selector(handleReconnectTap), for: .touchUpInside)
        bannerRetryButton.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [bannerDot, bannerTitleLabel, bannerRetryButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        let col = UIStackView(arrangedSubviews: [topRow, bannerDetailLabel])
        col.axis = .vertical
        col.spacing = 6
        col.translatesAutoresizingMaskIntoConstraints = false
        bannerCard.addSubview(col)

        NSLayoutConstraint.activate([
            bannerDot.widthAnchor.constraint(equalToConstant: 9),
            bannerDot.heightAnchor.constraint(equalToConstant: 9),
            col.topAnchor.constraint(equalTo: bannerCard.topAnchor, constant: 12),
            col.bottomAnchor.constraint(equalTo: bannerCard.bottomAnchor, constant: -12),
            col.leadingAnchor.constraint(equalTo: bannerCard.leadingAnchor, constant: 14),
            col.trailingAnchor.constraint(equalTo: bannerCard.trailingAnchor, constant: -14)
        ])
    }

    private func setupSystemCard() {
        systemTempRow.isHidden = true
        [hostRow, osRow, kernelRow, cpuModelRow, uptimeRow, latencyRow, systemTempRow, ipRow].forEach {
            systemCard.contentStack.addArrangedSubview($0)
        }
    }

    private func setupCPUCard() {
        cpuHeroLabel.font = Theme.monoFont(size: 28, weight: .bold)
        cpuHeroLabel.textColor = Theme.cpu
        cpuHeroLabel.text = "--"

        cpuSubLabel.font = Theme.monoFont(size: 12, weight: .medium)
        cpuSubLabel.textColor = .secondaryLabel
        cpuSubLabel.textAlignment = .right
        cpuSubLabel.numberOfLines = 2

        let topRow = UIStackView(arrangedSubviews: [cpuHeroLabel, cpuSubLabel])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        cpuChart.translatesAutoresizingMaskIntoConstraints = false
        cpuChart.heightAnchor.constraint(equalToConstant: 96).isActive = true

        var toggleCfg = UIButton.Configuration.plain()
        toggleCfg.title = "展开单核使用率"
        toggleCfg.image = UIImage(systemName: "chevron.down")
        toggleCfg.imagePlacement = .trailing
        toggleCfg.imagePadding = 6
        toggleCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 2, trailing: 0)
        toggleCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .medium)
            return out
        }
        coresToggleButton.configuration = toggleCfg
        coresToggleButton.accessibilityIdentifier = "detail.cpu.cores.toggle"
        coresToggleButton.contentHorizontalAlignment = .leading
        coresToggleButton.addTarget(self, action: #selector(handleTogglePerCore), for: .touchUpInside)

        coresGridStack.axis = .vertical
        coresGridStack.spacing = 6
        coresGridStack.isHidden = true

        cpuTempRow.isHidden = true

        cpuCard.contentStack.addArrangedSubview(topRow)
        cpuCard.contentStack.addArrangedSubview(cpuChart)
        cpuCard.contentStack.addArrangedSubview(cpuBreakdownRow)
        cpuCard.contentStack.addArrangedSubview(cpuTempRow)
        cpuCard.contentStack.addArrangedSubview(coresToggleButton)
        cpuCard.contentStack.addArrangedSubview(coresGridStack)
    }

    private func setupMemoryCard() {
        memChart.translatesAutoresizingMaskIntoConstraints = false
        memChart.heightAnchor.constraint(equalToConstant: 88).isActive = true

        memCard.contentStack.addArrangedSubview(memProgress)
        memCard.contentStack.addArrangedSubview(memChart)
        memCard.contentStack.addArrangedSubview(memAvailableRow)
        memCard.contentStack.addArrangedSubview(swapProgress)
    }

    private func setupNetworkCard() {
        rxBigLabel.font = Theme.monoFont(size: 15, weight: .semibold)
        rxBigLabel.textColor = Theme.networkRx
        rxBigLabel.text = "↓ --"

        txBigLabel.font = Theme.monoFont(size: 15, weight: .semibold)
        txBigLabel.textColor = Theme.networkTx
        txBigLabel.textAlignment = .right
        txBigLabel.text = "↑ --"

        netSpeedRow.axis = .horizontal
        netSpeedRow.distribution = .fillEqually
        netSpeedRow.addArrangedSubview(rxBigLabel)
        netSpeedRow.addArrangedSubview(txBigLabel)

        netChart.translatesAutoresizingMaskIntoConstraints = false
        netChart.heightAnchor.constraint(equalToConstant: 92).isActive = true

        interfacesStack.axis = .vertical
        interfacesStack.spacing = 6

        netCard.contentStack.addArrangedSubview(netSpeedRow)
        netCard.contentStack.addArrangedSubview(netChart)
        netCard.contentStack.addArrangedSubview(netTotalsRow)
        netCard.contentStack.addArrangedSubview(vnstatRow)
        netCard.contentStack.addArrangedSubview(interfacesStack)
    }

    private func setupDiskCard() {
        mountsStack.axis = .vertical
        mountsStack.spacing = 10

        emptyMountsLabel.text = "暂无挂载点数据"
        emptyMountsLabel.font = .systemFont(ofSize: 13)
        emptyMountsLabel.textColor = .tertiaryLabel
        emptyMountsLabel.isHidden = true
        mountsStack.addArrangedSubview(emptyMountsLabel)

        diskTempRow.isHidden = true
        diskCard.contentStack.addArrangedSubview(diskIORow)
        diskCard.contentStack.addArrangedSubview(diskTempRow)
        diskCard.contentStack.addArrangedSubview(mountsStack)
    }

    private func setupThermalCard() {
        thermalStack.axis = .vertical
        thermalStack.spacing = 10
        thermalCard.contentStack.addArrangedSubview(thermalStack)
    }

    private func setupGPUCard() {
        gpuStack.axis = .vertical
        gpuStack.spacing = 12
        gpuCard.contentStack.addArrangedSubview(gpuStack)
    }

    // MARK: - Actions

    @objc private func handleReconnectTap() {
        onReconnectTapped?()
    }

    @objc private func handleTogglePerCore() {
        Haptics.light()
        isPerCoreExpanded.toggle()
        coresGridStack.isHidden = !isPerCoreExpanded
        updateCoresToggleTitleIfNeeded(coreCount: lastCoreUsage.count)
        if isPerCoreExpanded {
            updatePerCoreGridInPlace(lastCoreUsage)
        }
    }

    private func updateCoresToggleTitleIfNeeded(coreCount: Int) {
        guard coreCount != lastToggleCoreCount || isPerCoreExpanded != lastToggleExpandedState else { return }
        lastToggleCoreCount = coreCount
        lastToggleExpandedState = isPerCoreExpanded
        var cfg = coresToggleButton.configuration ?? .plain()
        cfg.title = isPerCoreExpanded ? "收起单核使用率（\(coreCount) 核）" : "展开单核使用率（\(coreCount) 核）"
        cfg.image = UIImage(systemName: isPerCoreExpanded ? "chevron.up" : "chevron.down")
        coresToggleButton.configuration = cfg
    }

    // MARK: - Update

    func update(
        config: ServerConfig,
        connectionState: ServerConnectionState,
        staticInfo: StaticSystemInfo?,
        snapshot: MetricSnapshot?,
        historyPoints: [TimeSeriesPoint],
        speedUnit: SpeedUnit,
        includeVirtualNetwork: Bool,
        showAllDiskMounts: Bool
    ) {
        // 1. Status Banner
        let hideBanner = connectionState.isConnected
        if bannerCard.isHidden != hideBanner {
            bannerCard.isHidden = hideBanner
        }
        if !hideBanner {
            bannerDot.backgroundColor = Theme.colorForConnectionState(connectionState)
            let statusLabel = connectionState.statusLabel
            if bannerTitleLabel.text != statusLabel { bannerTitleLabel.text = statusLabel }
            let detail = connectionState.errorDetail ?? config.displayAddress
            if bannerDetailLabel.text != detail { bannerDetailLabel.text = detail }
        }

        // 2. System Info (skip static metadata string formatting unless changed)
        systemCard.setTrailingText(connectionState.statusLabel, color: Theme.colorForConnectionState(connectionState))
        let displayAddress = config.displayAddress
        if staticInfo != lastStaticInfo || displayAddress != lastHostAddress {
            lastStaticInfo = staticInfo
            lastHostAddress = displayAddress
            let hostText = staticInfo?.hostname ?? config.effectiveSSHTarget
            hostRow.setValue("\(hostText) (\(displayAddress))")
            osRow.setValue(staticInfo?.osDisplayString ?? "--")
            if let info = staticInfo {
                kernelRow.setValue("\(info.kernelVersion) · \(info.architecture)")
                cpuModelRow.setValue("\(info.cpuModel) (\(info.coreSummary))")
                let hideIP = info.interfaceIPs.isEmpty
                if ipRow.isHidden != hideIP { ipRow.isHidden = hideIP }
                if !hideIP {
                    ipRow.setValue(info.interfaceIPs.joined(separator: ", "))
                }
            } else {
                kernelRow.setValue("--")
                cpuModelRow.setValue("--")
                if !ipRow.isHidden { ipRow.isHidden = true }
            }
        }
        let uptimeMin = snapshot.map { Int($0.uptimeSeconds) / 60 } ?? -1
        if uptimeMin != lastUptimeMinute {
            lastUptimeMinute = uptimeMin
            uptimeRow.setValue(snapshot.map { MetricFormatters.formatUptime($0.uptimeSeconds) } ?? "--")
        }
        let latencyTenth = snapshot?.latencyMs.map { Int(($0 * 10.0).rounded()) } ?? Int.min
        if latencyTenth != lastLatencyTenth {
            lastLatencyTenth = latencyTenth
            latencyRow.setValue(MetricFormatters.formatLatency(snapshot?.latencyMs))
        }

        guard let snapshot else {
            if cpuHeroLabel.text != "--" { cpuHeroLabel.text = "--" }
            if cpuSubLabel.text != "等待数据…" { cpuSubLabel.text = "等待数据…" }
            cpuChart.clear(maxY: 100, maxLabel: "100%", midLabel: "50%")
            memChart.clear(maxY: 100, maxLabel: "100%", midLabel: "50%")
            netChart.clear(maxY: 1024, maxLabel: "--", midLabel: "--")
            if !systemTempRow.isHidden { systemTempRow.isHidden = true }
            if !cpuTempRow.isHidden { cpuTempRow.isHidden = true }
            if !diskTempRow.isHidden { diskTempRow.isHidden = true }
            if !thermalCard.isHidden { thermalCard.isHidden = true }
            if !gpuCard.isHidden { gpuCard.isHidden = true }
            return
        }

        // 2.5 System Temperature Row (System / SoC / Battery / fallback)
        let thermal = snapshot.thermal
        var sysTempParts: [String] = []
        if let sysT = thermal.systemCelsius {
            sysTempParts.append("主板 \(MetricFormatters.formatTemperature(sysT))")
        }
        if let batSensor = thermal.sensors.first(where: { $0.category == .battery }) {
            sysTempParts.append("电池 \(MetricFormatters.formatTemperature(batSensor.celsius))")
        }
        if sysTempParts.isEmpty, let primaryTemp = thermal.primaryCelsius {
            sysTempParts.append("\(thermal.primaryLabel) \(MetricFormatters.formatTemperature(primaryTemp))")
        }
        if !sysTempParts.isEmpty {
            if systemTempRow.isHidden { systemTempRow.isHidden = false }
            let peak = thermal.systemCelsius ?? thermal.primaryCelsius ?? 0
            systemTempRow.setValue(sysTempParts.joined(separator: " · "), color: Theme.colorForTemperature(peak))
        } else if !systemTempRow.isHidden {
            systemTempRow.isHidden = true
        }

        // 3. CPU
        let cpu = snapshot.cpu
        let cpuColor = Theme.colorForUsagePercent(cpu.totalPercent, baseColor: Theme.cpu)
        let heroText = MetricFormatters.formatPercent(cpu.totalPercent)
        if cpuHeroLabel.text != heroText { cpuHeroLabel.text = heroText }
        cpuHeroLabel.textColor = cpuColor

        let subText = "用户 \(MetricFormatters.formatPercent(cpu.userPercent, decimals: 1)) · 系统 \(MetricFormatters.formatPercent(cpu.systemPercent, decimals: 1))\nI/O \(MetricFormatters.formatPercent(cpu.iowaitPercent, decimals: 1)) · 空闲 \(MetricFormatters.formatPercent(cpu.idlePercent, decimals: 1))"
        if cpuSubLabel.text != subText { cpuSubLabel.text = subText }
        cpuCard.setTrailingText(staticInfo?.coreSummary)
        cpuBreakdownRow.setValue(MetricFormatters.formatLoadAverage(cpu.load1, cpu.load5, cpu.load15))

        if let cpuTemp = thermal.cpuCelsius {
            if cpuTempRow.isHidden { cpuTempRow.isHidden = false }
            cpuTempRow.setValue(
                MetricFormatters.formatTemperature(cpuTemp, decimals: 1),
                color: Theme.colorForTemperature(cpuTemp)
            )
        } else if !cpuTempRow.isHidden {
            cpuTempRow.isHidden = true
        }

        cpuChart.updateSingle(
            points: historyPoints,
            keyPath: \.cpuTotal,
            color: cpuColor,
            fillAlpha: 0.24,
            maxY: 100,
            maxLabel: "100%",
            midLabel: "50%"
        )

        lastCoreUsage = cpu.perCoreUsage
        let hideCoresToggle = cpu.perCoreUsage.isEmpty
        if coresToggleButton.isHidden != hideCoresToggle {
            coresToggleButton.isHidden = hideCoresToggle
        }
        if !hideCoresToggle {
            updateCoresToggleTitleIfNeeded(coreCount: cpu.perCoreUsage.count)
            if isPerCoreExpanded {
                updatePerCoreGridInPlace(cpu.perCoreUsage)
            }
        } else if !coresGridStack.isHidden {
            coresGridStack.isHidden = true
        }

        // 4. Memory & Swap
        let mem = snapshot.memory
        let memColor = Theme.colorForUsagePercent(mem.usedPercent, baseColor: Theme.memory)
        let memPctStr = MetricFormatters.formatPercent(mem.usedPercent)
        memCard.setTrailingText(memPctStr, color: memColor)
        memProgress.configure(
            title: "已用 \(MetricFormatters.formatBytes(mem.usedBytes)) / \(MetricFormatters.formatBytes(mem.totalBytes))",
            detail: memPctStr,
            percent: mem.usedPercent,
            tintColor: memColor
        )
        memChart.updateSingle(
            points: historyPoints,
            keyPath: \.memUsedPercent,
            color: memColor,
            fillAlpha: 0.24,
            maxY: 100,
            maxLabel: "100%",
            midLabel: "50%"
        )
        memAvailableRow.setValue(
            "\(MetricFormatters.formatBytes(mem.availableBytes)) / \(MetricFormatters.formatBytes(mem.cachedBytes)) / \(MetricFormatters.formatBytes(mem.buffersBytes))"
        )
        let hideSwap = !mem.hasSwap
        if swapProgress.isHidden != hideSwap { swapProgress.isHidden = hideSwap }
        if mem.hasSwap {
            swapProgress.configure(
                title: "Swap \(MetricFormatters.formatBytes(mem.swapUsedBytes)) / \(MetricFormatters.formatBytes(mem.swapTotalBytes))",
                detail: MetricFormatters.formatPercent(mem.swapUsedPercent),
                percent: mem.swapUsedPercent,
                tintColor: Theme.colorForUsagePercent(mem.swapUsedPercent, baseColor: Theme.swap)
            )
        }

        // 5. Network
        let net = snapshot.network
        let rx = net.totalRxBytesPerSec(includeVirtual: includeVirtualNetwork)
        let tx = net.totalTxBytesPerSec(includeVirtual: includeVirtualNetwork)
        let rxText = "↓ \(MetricFormatters.formatSpeed(rx, unit: speedUnit))"
        let txText = "↑ \(MetricFormatters.formatSpeed(tx, unit: speedUnit))"
        if rxBigLabel.text != rxText { rxBigLabel.text = rxText }
        if txBigLabel.text != txText { txBigLabel.text = txText }

        let maxNet = ChartSampler.niceMaxValue(
            in: historyPoints,
            keyPath1: \.netRxBytesPerSec,
            keyPath2: \.netTxBytesPerSec,
            minimum: 1024
        )
        netChart.updateDual(
            points: historyPoints,
            keyPath1: \.netRxBytesPerSec,
            color1: Theme.networkRx,
            fillAlpha1: 0.20,
            keyPath2: \.netTxBytesPerSec,
            color2: Theme.networkTx,
            fillAlpha2: 0.14,
            maxY: maxNet,
            maxLabel: MetricFormatters.formatSpeed(maxNet, unit: speedUnit),
            midLabel: MetricFormatters.formatSpeed(maxNet * 0.5, unit: speedUnit)
        )

        let bootRx = MetricFormatters.formatBytes(net.totalBootRxBytes(includeVirtual: includeVirtualNetwork))
        let bootTx = MetricFormatters.formatBytes(net.totalBootTxBytes(includeVirtual: includeVirtualNetwork))
        netTotalsRow.setValue("\(bootRx) / \(bootTx)")

        if let vnstat = net.vnstat {
            if vnstatRow.isHidden { vnstatRow.isHidden = false }
            vnstatRow.setValue(
                "\(MetricFormatters.formatBytes(vnstat.todayTotalBytes)) / \(MetricFormatters.formatBytes(vnstat.monthTotalBytes))"
            )
        } else if !vnstatRow.isHidden {
            vnstatRow.isHidden = true
        }

        let visibleIfaces = net.filteredInterfaces(includeVirtual: includeVirtualNetwork)
        netCard.setTrailingText("\(visibleIfaces.count) 网卡")
        updateInterfacesInPlace(visibleIfaces, speedUnit: speedUnit)

        // 6. Disk & I/O
        let diskIO = snapshot.diskIO
        diskIORow.setValue(
            "\(MetricFormatters.formatSpeed(diskIO.readBytesPerSec, unit: .bytesPerSec)) / \(MetricFormatters.formatSpeed(diskIO.writeBytesPerSec, unit: .bytesPerSec))"
        )
        let visibleMounts = snapshot.filteredDiskMounts(showAll: showAllDiskMounts)
        diskCard.setTrailingText("\(visibleMounts.count) 挂载点")

        let diskSensors = thermal.sensors.filter { $0.category == .disk }
        if !diskSensors.isEmpty {
            if diskTempRow.isHidden { diskTempRow.isHidden = false }
            let maxDiskTemp = diskSensors.map(\.celsius).max() ?? 0
            let diskTempText = diskSensors.count == 1
                ? MetricFormatters.formatTemperature(diskSensors[0].celsius, decimals: 1)
                : diskSensors.map { "\($0.name) \(MetricFormatters.formatTemperature($0.celsius))" }.joined(separator: " · ")
            diskTempRow.setValue(diskTempText, color: Theme.colorForTemperature(maxDiskTemp))
        } else if !diskTempRow.isHidden {
            diskTempRow.isHidden = true
        }

        updateDiskMountsInPlace(visibleMounts)

        // 6.5 Thermal Sensors
        if thermal.hasTemperature {
            if thermalCard.isHidden { thermalCard.isHidden = false }
            if let maxTemp = thermal.maxCelsius {
                thermalCard.setTrailingText(
                    "最高 \(MetricFormatters.formatTemperature(maxTemp))",
                    color: Theme.colorForTemperature(maxTemp)
                )
            } else {
                thermalCard.setTrailingText(nil)
            }
            updateThermalSensorsInPlace(thermal)
        } else if !thermalCard.isHidden {
            thermalCard.isHidden = true
        }

        // 7. GPU
        if snapshot.gpus.hasGPU {
            if gpuCard.isHidden { gpuCard.isHidden = false }
            if let maxUtil = snapshot.gpus.maxUtilizationPercent {
                gpuCard.setTrailingText(MetricFormatters.formatPercent(maxUtil, decimals: 0), color: Theme.gpu)
            } else {
                gpuCard.setTrailingText("\(snapshot.gpus.devices.count) 设备")
            }
            updateGPUDevicesInPlace(snapshot.gpus.devices)
        } else if !gpuCard.isHidden {
            gpuCard.isHidden = true
        }
    }

    // MARK: - Zero-Churn View Pool Updaters

    private func updatePerCoreGridInPlace(_ cores: [CoreUsage]) {
        let count = cores.count
        if builtCoreCount != count {
            builtCoreCount = count
            let neededRows = (count + 1) / 2
            while coreRowStacks.count < neededRows {
                let row = UIStackView()
                row.axis = .horizontal
                row.distribution = .fillEqually
                row.spacing = 10
                let left = MetricProgressBarView(barHeight: 5)
                let right = MetricProgressBarView(barHeight: 5)
                row.addArrangedSubview(left)
                row.addArrangedSubview(right)
                coresGridStack.addArrangedSubview(row)
                coreRowStacks.append(row)
                coreBarPool.append(left)
                coreBarPool.append(right)
            }
            for rowIdx in 0..<coreRowStacks.count {
                coreRowStacks[rowIdx].isHidden = (rowIdx >= neededRows)
            }
            for barIdx in 0..<coreBarPool.count {
                coreBarPool[barIdx].alpha = barIdx < count ? 1.0 : 0.0
            }
        }

        for i in 0..<count {
            let core = cores[i]
            coreBarPool[i].configure(
                title: "CPU \(core.id)",
                detail: MetricFormatters.formatPercent(core.usagePercent, decimals: 0),
                percent: core.usagePercent,
                tintColor: Theme.colorForUsagePercent(core.usagePercent, baseColor: Theme.cpu)
            )
        }
    }

    private func updateInterfacesInPlace(_ interfaces: [NetworkInterfaceMetrics], speedUnit: SpeedUnit) {
        let count = min(interfaces.count, 8)
        while interfaceRowPool.count < count {
            let row = KeyValueRowView(key: "", monospacedValue: true)
            interfacesStack.addArrangedSubview(row)
            interfaceRowPool.append(row)
        }
        for i in 0..<interfaceRowPool.count {
            let row = interfaceRowPool[i]
            if i < count {
                let iface = interfaces[i]
                if row.isHidden { row.isHidden = false }
                row.setKey(iface.isVirtual ? "\(iface.name) (虚拟)" : iface.name)
                let rxStr = MetricFormatters.formatSpeed(iface.rxBytesPerSec, unit: speedUnit)
                let txStr = MetricFormatters.formatSpeed(iface.txBytesPerSec, unit: speedUnit)
                row.setValue("↓\(rxStr)  ↑\(txStr)")
            } else if !row.isHidden {
                row.isHidden = true
            }
        }
    }

    private func updateDiskMountsInPlace(_ mounts: [DiskMountMetrics]) {
        let count = mounts.count
        let showEmpty = (count == 0)
        if emptyMountsLabel.isHidden == showEmpty {
            emptyMountsLabel.isHidden = !showEmpty
        }

        while mountBarPool.count < count {
            let bar = MetricProgressBarView(barHeight: 6)
            mountsStack.addArrangedSubview(bar)
            mountBarPool.append(bar)
        }
        for i in 0..<mountBarPool.count {
            let bar = mountBarPool[i]
            if i < count {
                let mount = mounts[i]
                if bar.isHidden { bar.isHidden = false }
                let title = "\(mount.mountPoint)  (\(mount.filesystem))"
                let detail = "\(MetricFormatters.formatBytes(mount.usedBytes)) / \(MetricFormatters.formatBytes(mount.totalBytes)) (\(MetricFormatters.formatPercent(mount.usedPercent, decimals: 0)))"
                bar.configure(
                    title: title,
                    detail: detail,
                    percent: mount.usedPercent,
                    tintColor: Theme.colorForUsagePercent(mount.usedPercent, baseColor: Theme.disk)
                )
            } else if !bar.isHidden {
                bar.isHidden = true
            }
        }
    }

    private func updateThermalSensorsInPlace(_ thermal: ThermalMetrics) {
        let sensors: [ThermalSensorReading]
        if !thermal.sensors.isEmpty {
            sensors = thermal.sensors
        } else {
            var fallback: [ThermalSensorReading] = []
            if let cpuT = thermal.cpuCelsius {
                fallback.append(ThermalSensorReading(id: "cpu", name: "CPU", category: .cpu, celsius: cpuT))
            }
            if let gpuT = thermal.gpuCelsius {
                fallback.append(ThermalSensorReading(id: "gpu", name: "GPU", category: .gpu, celsius: gpuT))
            }
            if let sysT = thermal.systemCelsius {
                fallback.append(ThermalSensorReading(id: "sys", name: "系统", category: .motherboard, celsius: sysT))
            }
            sensors = fallback
        }

        let count = sensors.count
        while thermalBarPool.count < count {
            let bar = MetricProgressBarView(barHeight: 6)
            thermalStack.addArrangedSubview(bar)
            thermalBarPool.append(bar)
        }
        for i in 0..<thermalBarPool.count {
            let bar = thermalBarPool[i]
            if i < count {
                let sensor = sensors[i]
                if bar.isHidden { bar.isHidden = false }
                let scaleMax = max(100.0, sensor.criticalCelsius ?? 100.0)
                let pct = min(100.0, max(0.0, (sensor.celsius / scaleMax) * 100.0))
                let detail: String
                if let crit = sensor.criticalCelsius, crit > 0 {
                    detail = "\(MetricFormatters.formatTemperature(sensor.celsius, decimals: 1)) / \(MetricFormatters.formatTemperature(crit))"
                } else {
                    detail = MetricFormatters.formatTemperature(sensor.celsius, decimals: 1)
                }
                bar.configure(
                    title: sensor.name,
                    detail: detail,
                    percent: pct,
                    tintColor: Theme.colorForTemperature(sensor.celsius)
                )
            } else if !bar.isHidden {
                bar.isHidden = true
            }
        }
    }

    private func updateGPUDevicesInPlace(_ devices: [GPUDeviceMetrics]) {
        let count = devices.count
        while gpuDevicePool.count < count {
            let block = GPUDeviceBlockView()
            gpuStack.addArrangedSubview(block)
            gpuDevicePool.append(block)
        }
        for i in 0..<gpuDevicePool.count {
            let block = gpuDevicePool[i]
            if i < count {
                if block.isHidden { block.isHidden = false }
                block.configure(with: devices[i])
            } else if !block.isHidden {
                block.isHidden = true
            }
        }
    }
}

/// Reusable GPU device telemetry block with pooled per-engine bars (zero per-tick view allocation).
private final class GPUDeviceBlockView: UIView {
    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let utilBar = MetricProgressBarView(barHeight: 6)
    private let memBar = MetricProgressBarView(barHeight: 5)
    private let metaRow = KeyValueRowView(key: "状态", monospacedValue: true)
    private let enginesStack = UIStackView()
    private var engineBarPool: [MetricProgressBarView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2

        enginesStack.axis = .vertical
        enginesStack.spacing = 6

        stack.axis = .vertical
        stack.spacing = 6
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(utilBar)
        stack.addArrangedSubview(memBar)
        stack.addArrangedSubview(metaRow)
        stack.addArrangedSubview(enginesStack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with device: GPUDeviceMetrics) {
        let header = "\(device.name)  ·  \(device.kind.displayLabel) [\(device.telemetrySource.badgeLabel)]"
        if titleLabel.text != header { titleLabel.text = header }

        if let util = device.utilizationPercent {
            if utilBar.isHidden { utilBar.isHidden = false }
            utilBar.configure(
                title: "GPU 占用",
                detail: MetricFormatters.formatPercent(util, decimals: 0),
                percent: util,
                tintColor: Theme.colorForUsagePercent(util, baseColor: Theme.gpu)
            )
        } else if !utilBar.isHidden {
            utilBar.isHidden = true
        }

        if let used = device.memoryUsedBytes, let total = device.memoryTotalBytes, total > 0 {
            if memBar.isHidden { memBar.isHidden = false }
            let pct = device.memoryUsedPercent ?? 0
            let label = device.memoryIsShared ? "共享显存" : "显存"
            memBar.configure(
                title: label,
                detail: "\(MetricFormatters.formatBytes(used)) / \(MetricFormatters.formatBytes(total))",
                percent: pct,
                tintColor: Theme.colorForUsagePercent(pct, baseColor: Theme.memory)
            )
        } else if !memBar.isHidden {
            memBar.isHidden = true
        }

        var metaParts: [String] = []
        if let temp = device.temperatureCelsius {
            metaParts.append("\(MetricFormatters.formatFixed(temp, decimals: 0))°C")
        }
        if let power = device.powerWatts {
            metaParts.append("\(MetricFormatters.formatFixed(power, decimals: 1)) W")
        }
        if let clock = device.clockMHz {
            if let maxClock = device.maxClockMHz {
                metaParts.append("\(Int(clock)) / \(Int(maxClock)) MHz")
            } else {
                metaParts.append("\(Int(clock)) MHz")
            }
        }
        if metaParts.isEmpty {
            if !metaRow.isHidden { metaRow.isHidden = true }
        } else {
            if metaRow.isHidden { metaRow.isHidden = false }
            metaRow.setValue(metaParts.joined(separator: "  ·  "))
        }

        let engineCount = device.engines.count
        if enginesStack.isHidden != (engineCount == 0) {
            enginesStack.isHidden = (engineCount == 0)
        }
        while engineBarPool.count < engineCount {
            let bar = MetricProgressBarView(barHeight: 4)
            enginesStack.addArrangedSubview(bar)
            engineBarPool.append(bar)
        }
        for i in 0..<engineBarPool.count {
            let bar = engineBarPool[i]
            if i < engineCount {
                let engine = device.engines[i]
                if bar.isHidden { bar.isHidden = false }
                bar.configure(
                    title: engine.name,
                    detail: MetricFormatters.formatPercent(engine.utilizationPercent, decimals: 0),
                    percent: engine.utilizationPercent,
                    tintColor: Theme.gpu
                )
            } else if !bar.isHidden {
                bar.isHidden = true
            }
        }
    }
}

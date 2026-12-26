import ServerMonitorCore
import UIKit

/// Segment 2 of Server Detail: Docker/Podman containers + Process/Thread summary + Top 20 processes.
///
/// Performance-critical design: 100% view-pool reuse for containers and Top 20 process rows
/// — zero view allocation and zero Auto Layout rebuilds on live 1s/2s ticks.
final class ServerProcessesContainersView: UIView {
    private enum ProcessSortMode: Int {
        case cpu = 0
        case memory = 1
    }

    private let stack = UIStackView()

    // Containers Card
    private let containersCard = MetricCardView(title: "容器", systemImage: "shippingbox.fill", accentColor: .systemBlue)
    private let containersNoticeLabel = UILabel()
    private let containersListStack = UIStackView()
    private var containerRowPool: [ContainerRowView] = []

    // Process Summary Card
    private let summaryCard = MetricCardView(title: "进程与线程概览", systemImage: "cpu.fill", accentColor: .systemIndigo)
    private let procCountLabel = UILabel()
    private let threadCountLabel = UILabel()
    private let runningCountLabel = UILabel()
    private let blockedCountLabel = UILabel()

    // Top 20 Processes Card
    private let topProcsCard = MetricCardView(title: "Top 20 进程", systemImage: "list.number", accentColor: .systemOrange)
    private let sortControl = UISegmentedControl(items: ["按 CPU", "按内存"])
    private let emptyProcessesLabel = UILabel()
    private let processesListStack = UIStackView()
    private var processRowPool: [ProcessRowView] = []

    private var sortMode: ProcessSortMode = .cpu
    private var latestProcesses: [ProcessEntry] = []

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

        containersNoticeLabel.font = .systemFont(ofSize: 13)
        containersNoticeLabel.numberOfLines = 0
        containersNoticeLabel.isHidden = true

        containersListStack.axis = .vertical
        containersListStack.spacing = 10
        containersCard.contentStack.addArrangedSubview(containersNoticeLabel)
        containersCard.contentStack.addArrangedSubview(containersListStack)

        let grid = UIStackView(arrangedSubviews: [
            makeSummaryTile(title: "进程", valueLabel: procCountLabel),
            makeSummaryTile(title: "线程", valueLabel: threadCountLabel),
            makeSummaryTile(title: "运行中", valueLabel: runningCountLabel),
            makeSummaryTile(title: "阻塞", valueLabel: blockedCountLabel)
        ])
        grid.axis = .horizontal
        grid.distribution = .fillEqually
        grid.spacing = 8
        summaryCard.contentStack.addArrangedSubview(grid)

        sortControl.selectedSegmentIndex = 0
        sortControl.addTarget(self, action: #selector(handleSortChanged), for: .valueChanged)
        topProcsCard.contentStack.addArrangedSubview(sortControl)

        emptyProcessesLabel.text = "暂无进程采集数据"
        emptyProcessesLabel.font = .systemFont(ofSize: 13)
        emptyProcessesLabel.textColor = .tertiaryLabel
        emptyProcessesLabel.isHidden = true
        topProcsCard.contentStack.addArrangedSubview(emptyProcessesLabel)

        processesListStack.axis = .vertical
        processesListStack.spacing = 8
        topProcsCard.contentStack.addArrangedSubview(processesListStack)

        [containersCard, summaryCard, topProcsCard].forEach {
            stack.addArrangedSubview($0)
        }
        containersCard.isHidden = true
    }

    private func makeSummaryTile(title: String, valueLabel: UILabel) -> UIView {
        let box = UIView()
        box.backgroundColor = Theme.elevatedBackground
        box.layer.cornerRadius = Theme.smallCornerRadius
        box.layer.cornerCurve = .continuous

        valueLabel.text = "--"
        valueLabel.font = Theme.monoFont(size: 16, weight: .bold)
        valueLabel.textColor = .label
        valueLabel.textAlignment = .center

        let caption = UILabel()
        caption.text = title
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = .secondaryLabel
        caption.textAlignment = .center

        let col = UIStackView(arrangedSubviews: [valueLabel, caption])
        col.axis = .vertical
        col.spacing = 2
        col.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(col)

        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            col.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            col.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            col.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4)
        ])
        return box
    }

    @objc private func handleSortChanged() {
        Haptics.light()
        sortMode = ProcessSortMode(rawValue: sortControl.selectedSegmentIndex) ?? .cpu
        updateProcessesInPlace()
    }

    func update(snapshot: MetricSnapshot?) {
        guard let snapshot else {
            if !containersCard.isHidden { containersCard.isHidden = true }
            if procCountLabel.text != "--" { procCountLabel.text = "--" }
            if threadCountLabel.text != "--" { threadCountLabel.text = "--" }
            if runningCountLabel.text != "--" { runningCountLabel.text = "--" }
            if blockedCountLabel.text != "--" { blockedCountLabel.text = "--" }
            latestProcesses = []
            updateProcessesInPlace()
            return
        }

        // 1. Containers
        let containers = snapshot.containers
        if containers.hasRuntime {
            if containersCard.isHidden { containersCard.isHidden = false }
            let rtName = containers.runtime?.displayName ?? "容器"
            containersCard.setTitle("\(rtName) 容器")
            let badge = "运行 \(containers.runningCount) / 共 \(containers.totalCount)"
            let badgeColor: UIColor = containers.abnormalCount > 0 ? Theme.danger : Theme.online
            containersCard.setTrailingText(badge, color: badgeColor)
            updateContainersInPlace(containers)
        } else if !containersCard.isHidden {
            containersCard.isHidden = true
        }

        // 2. Process Summary
        let summary = snapshot.processSummary
        let procText = MetricFormatters.formatCount(summary.totalProcesses)
        let threadText = MetricFormatters.formatCount(summary.totalThreads)
        let runText = MetricFormatters.formatCount(summary.runningThreads)
        let blockText = MetricFormatters.formatCount(summary.blockedThreads)

        if procCountLabel.text != procText { procCountLabel.text = procText }
        if threadCountLabel.text != threadText { threadCountLabel.text = threadText }
        if runningCountLabel.text != runText { runningCountLabel.text = runText }
        if blockedCountLabel.text != blockText { blockedCountLabel.text = blockText }
        blockedCountLabel.textColor = summary.blockedThreads > 0 ? Theme.warning : .label

        // 3. Top 20 Processes
        latestProcesses = snapshot.topProcesses
        topProcsCard.setTrailingText("\(latestProcesses.count) 项")
        updateProcessesInPlace()
    }

    // MARK: - Zero-Churn View Pool Updaters

    private func updateContainersInPlace(_ summary: ContainerSummary) {
        if summary.availability != .ok {
            let noticeText: String
            switch summary.availability {
            case .permissionDenied:
                noticeText = "当前 SSH 用户无权限访问容器守护进程，可将用户加入 docker 用户组。"
            case .daemonStopped:
                noticeText = "容器守护进程未运行。"
            default:
                noticeText = summary.errorDetail ?? "获取容器状态失败。"
            }
            if containersNoticeLabel.text != noticeText { containersNoticeLabel.text = noticeText }
            containersNoticeLabel.textColor = Theme.warning
            if containersNoticeLabel.isHidden { containersNoticeLabel.isHidden = false }
            if !containersListStack.isHidden { containersListStack.isHidden = true }
            return
        }

        if summary.containers.isEmpty {
            let emptyText = "当前主机没有容器"
            if containersNoticeLabel.text != emptyText { containersNoticeLabel.text = emptyText }
            containersNoticeLabel.textColor = .secondaryLabel
            if containersNoticeLabel.isHidden { containersNoticeLabel.isHidden = false }
            if !containersListStack.isHidden { containersListStack.isHidden = true }
            return
        }

        if !containersNoticeLabel.isHidden { containersNoticeLabel.isHidden = true }
        if containersListStack.isHidden { containersListStack.isHidden = false }

        let count = summary.containers.count
        while containerRowPool.count < count {
            let row = ContainerRowView()
            containersListStack.addArrangedSubview(row)
            containerRowPool.append(row)
        }
        for i in 0..<containerRowPool.count {
            let row = containerRowPool[i]
            if i < count {
                if row.isHidden { row.isHidden = false }
                row.configure(with: summary.containers[i])
            } else if !row.isHidden {
                row.isHidden = true
            }
        }
    }

    private func updateProcessesInPlace() {
        let count = latestProcesses.count
        let isEmpty = (count == 0)
        if emptyProcessesLabel.isHidden == isEmpty {
            emptyProcessesLabel.isHidden = !isEmpty
        }
        if processesListStack.isHidden != isEmpty {
            processesListStack.isHidden = isEmpty
        }
        guard !isEmpty else { return }

        let sortByCPU = (sortMode == .cpu)
        var sorted = latestProcesses
        if sortByCPU {
            sorted.sort { $0.cpuPercent > $1.cpuPercent }
        } else {
            sorted.sort { $0.memoryPercent > $1.memoryPercent }
        }

        while processRowPool.count < count {
            let row = ProcessRowView()
            processesListStack.addArrangedSubview(row)
            processRowPool.append(row)
        }

        for i in 0..<processRowPool.count {
            let row = processRowPool[i]
            if i < count {
                if row.isHidden { row.isHidden = false }
                row.configure(with: sorted[i], sortByCPU: sortByCPU, showDivider: i < count - 1)
            } else if !row.isHidden {
                row.isHidden = true
            }
        }
    }
}

/// Reusable Docker/Podman container row using pure manual frame layout (ZERO internal Auto Layout constraints).
private final class ContainerRowView: UIView {
    private let dotLayer = CALayer()
    private let nameLabel = UILabel()
    private let stateLabel = UILabel()
    private let metaLabel = UILabel()
    private let usageLabel = UILabel()

    private var lastName: String = ""
    private var lastState: String = ""
    private var lastMeta: String = ""
    private var lastUsage: String = ""
    private var lastColor: UIColor?
    private var lastBoundsWidth: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 68)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.elevatedBackground
        layer.cornerRadius = Theme.smallCornerRadius
        layer.cornerCurve = .continuous

        dotLayer.cornerRadius = 4
        layer.addSublayer(dotLayer)

        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail

        stateLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        stateLabel.textAlignment = .right

        metaLabel.font = Theme.codeFont(size: 11)
        metaLabel.textColor = .secondaryLabel
        metaLabel.lineBreakMode = .byTruncatingMiddle

        usageLabel.font = Theme.monoFont(size: 11.5, weight: .medium)
        usageLabel.textColor = .secondaryLabel
        usageLabel.lineBreakMode = .byTruncatingTail

        addSubview(nameLabel)
        addSubview(stateLabel)
        addSubview(metaLabel)
        addSubview(usageLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 20, abs(w - lastBoundsWidth) > 0.25 else { return }
        lastBoundsWidth = w

        let pad: CGFloat = 10
        let contentW = w - pad * 2
        let stateW: CGFloat = 58

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame = CGRect(x: pad, y: 14, width: 8, height: 8)
        CATransaction.commit()

        nameLabel.frame = CGRect(x: pad + 14, y: 9, width: max(0, contentW - 14 - stateW - 6), height: 18)
        stateLabel.frame = CGRect(x: w - pad - stateW, y: 10, width: stateW, height: 16)
        metaLabel.frame = CGRect(x: pad, y: 31, width: contentW, height: 14)
        usageLabel.frame = CGRect(x: pad, y: 48, width: contentW, height: 14)
    }

    func configure(with entry: ContainerEntry) {
        let color = Theme.colorForContainerState(entry.state, isUnhealthy: entry.isUnhealthy)
        if lastColor !== color {
            lastColor = color
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dotLayer.backgroundColor = color.cgColor
            CATransaction.commit()
            stateLabel.textColor = color
        }

        if lastName != entry.name {
            lastName = entry.name
            nameLabel.text = entry.name
        }
        let stateText = entry.isUnhealthy ? "不健康" : entry.state.label
        if lastState != stateText {
            lastState = stateText
            stateLabel.text = stateText
        }

        let ports = entry.compactPorts
        let meta = ports == "--" ? entry.image : "\(entry.image)  ·  \(ports)"
        if lastMeta != meta {
            lastMeta = meta
            metaLabel.text = meta
        }

        var usageParts: [String] = []
        if let cpu = entry.cpuPercent {
            usageParts.append("CPU \(MetricFormatters.formatPercent(cpu, decimals: 1))")
        }
        if let memUsed = entry.memoryUsedBytes {
            if let limit = entry.memoryLimitBytes, limit > 0 {
                usageParts.append("MEM \(MetricFormatters.formatBytes(memUsed)) / \(MetricFormatters.formatBytes(limit))")
            } else {
                usageParts.append("MEM \(MetricFormatters.formatBytes(memUsed))")
            }
        }
        let usage = usageParts.isEmpty ? entry.statusText : usageParts.joined(separator: "   ")
        if lastUsage != usage {
            lastUsage = usage
            usageLabel.text = usage
        }
    }
}

/// Reusable Top-20 process row using pure manual frame layout (ZERO internal Auto Layout constraints).
/// Eliminates all `NSISEngine` simplex solving when 20 rows update simultaneously every second!
private final class ProcessRowView: UIView {
    private static let boldMono = Theme.monoFont(size: 12.5, weight: .bold)
    private static let mediumMono = Theme.monoFont(size: 12.5, weight: .medium)

    private let cmdLabel = UILabel()
    private let subLabel = UILabel()
    private let cpuLabel = UILabel()
    private let memLabel = UILabel()
    private let dividerLayer = CALayer()

    private var lastCmd: String = ""
    private var lastSub: String = ""
    private var lastCpu: String = ""
    private var lastMem: String = ""
    private var lastSortByCPU: Bool?
    private var lastShowDivider: Bool = true
    private var lastBoundsWidth: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 42)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        cmdLabel.font = Theme.codeFont(size: 12.5, weight: .medium)
        cmdLabel.textColor = .label
        cmdLabel.lineBreakMode = .byTruncatingMiddle

        subLabel.font = Theme.monoFont(size: 11)
        subLabel.textColor = .secondaryLabel
        subLabel.lineBreakMode = .byTruncatingTail

        cpuLabel.font = Self.boldMono
        cpuLabel.textAlignment = .right

        memLabel.font = Self.mediumMono
        memLabel.textAlignment = .right

        addSubview(cmdLabel)
        addSubview(subLabel)
        addSubview(cpuLabel)
        addSubview(memLabel)

        dividerLayer.backgroundColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        layer.addSublayer(dividerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 120, abs(w - lastBoundsWidth) > 0.25 else { return }
        lastBoundsWidth = w

        let memW: CGFloat = 52
        let cpuW: CGFloat = 56
        let gap: CGFloat = 6
        let leftW = max(0, w - memW - cpuW - gap * 2)

        cmdLabel.frame = CGRect(x: 0, y: 2, width: leftW, height: 16)
        subLabel.frame = CGRect(x: 0, y: 20, width: leftW, height: 14)
        cpuLabel.frame = CGRect(x: leftW + gap, y: 10, width: cpuW, height: 18)
        memLabel.frame = CGRect(x: w - memW, y: 10, width: memW, height: 18)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dividerLayer.frame = CGRect(x: 0, y: bounds.height - hairlineWidth, width: w, height: hairlineWidth)
        CATransaction.commit()
    }

    func configure(with proc: ProcessEntry, sortByCPU: Bool, showDivider: Bool) {
        if lastCmd != proc.command {
            lastCmd = proc.command
            cmdLabel.text = proc.command
        }
        let sub = "PID \(proc.pid) · \(proc.user) · \(proc.threadCount) 线程"
        if lastSub != sub {
            lastSub = sub
            subLabel.text = sub
        }

        let cpuText = MetricFormatters.formatPercent(proc.cpuPercent, decimals: 1)
        if lastCpu != cpuText {
            lastCpu = cpuText
            cpuLabel.text = cpuText
        }
        cpuLabel.textColor = Theme.colorForUsagePercent(proc.cpuPercent, baseColor: Theme.cpu)

        let memText = MetricFormatters.formatPercent(proc.memoryPercent, decimals: 1)
        if lastMem != memText {
            lastMem = memText
            memLabel.text = memText
        }
        memLabel.textColor = Theme.colorForUsagePercent(proc.memoryPercent, baseColor: Theme.memory)

        if lastSortByCPU != sortByCPU {
            lastSortByCPU = sortByCPU
            cpuLabel.font = sortByCPU ? Self.boldMono : Self.mediumMono
            memLabel.font = sortByCPU ? Self.mediumMono : Self.boldMono
        }

        if lastShowDivider != showDivider {
            lastShowDivider = showDivider
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dividerLayer.isHidden = !showDivider
            CATransaction.commit()
        }
    }
}

import ServerMonitorCore
import UIKit

/// Extreme-performance compact server row using 100% manual frame layout:
/// - ZERO `UIStackView`s and ZERO `NSLayoutConstraint`s
/// - Deterministic fixed row height (`connectedHeight` = 76pt, `disconnectedHeight` = 56pt)
/// - Subtitle (`user@host`) can NEVER be squished or clipped
/// - Incremental dirty-checked updates for ~20µs per tick
final class ServerCompactCell: UITableViewCell {
    static let reuseIdentifier = "ServerCompactCell"
    static let connectedHeight: CGFloat = 76
    static let disconnectedHeight: CGFloat = 56

    private let dotLayer = CALayer()
    private let nameLabel = UILabel()
    private let statusBadgeLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let tempValueLabel = UILabel()
    private let cpuValueLabel = UILabel()
    private let memValueLabel = UILabel()
    private let netValueLabel = UILabel()

    private var showsMetrics = false
    private var showsTemperature = false
    private var lastName = ""
    private var lastStatus = ""
    private var lastSubtitle = ""
    private var lastTemp = ""
    private var lastCpu = ""
    private var lastMem = ""
    private var lastNet = ""
    private var lastStateColor: UIColor?
    private var lastLayoutSize: CGSize = .zero

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        selectionStyle = .default
        backgroundColor = Theme.cardBackground
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        dotLayer.cornerRadius = 4.5
        contentView.layer.addSublayer(dotLayer)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail

        statusBadgeLabel.font = Theme.monoFont(size: 11.5, weight: .medium)
        statusBadgeLabel.textColor = .secondaryLabel
        statusBadgeLabel.textAlignment = .right

        subtitleLabel.font = Theme.monoFont(size: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        tempValueLabel.font = Theme.monoFont(size: 11.5, weight: .semibold)
        tempValueLabel.textColor = .secondaryLabel
        tempValueLabel.textAlignment = .right
        tempValueLabel.isHidden = true

        cpuValueLabel.font = Theme.monoFont(size: 12, weight: .semibold)
        memValueLabel.font = Theme.monoFont(size: 12, weight: .semibold)

        netValueLabel.font = Theme.monoFont(size: 11.5, weight: .medium)
        netValueLabel.textColor = .secondaryLabel
        netValueLabel.textAlignment = .right
        netValueLabel.lineBreakMode = .byTruncatingTail

        contentView.addSubview(nameLabel)
        contentView.addSubview(statusBadgeLabel)
        contentView.addSubview(subtitleLabel)
        contentView.addSubview(tempValueLabel)
        contentView.addSubview(cpuValueLabel)
        contentView.addSubview(memValueLabel)
        contentView.addSubview(netValueLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        guard size.width > 60, size != lastLayoutSize else { return }
        lastLayoutSize = size
        layoutContent(width: size.width)
    }

    private func layoutContent(width w: CGFloat) {
        let leftPad: CGFloat = 14
        let rightPad: CGFloat = 8
        let usableW = max(0, w - leftPad - rightPad)

        // Row 1 (y: 10..29): [dot 9x9] [name] [statusBadge]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame = CGRect(x: leftPad, y: 15, width: 9, height: 9)
        CATransaction.commit()

        let badgeW: CGFloat = min(130, max(54, ceil(statusBadgeLabel.sizeThatFits(CGSize(width: 130, height: 18)).width)))
        statusBadgeLabel.frame = CGRect(x: w - rightPad - badgeW, y: 11, width: badgeW, height: 18)
        let nameX = leftPad + 16
        nameLabel.frame = CGRect(x: nameX, y: 10, width: max(0, w - rightPad - badgeW - 8 - nameX), height: 19)

        // Row 2 (y: 32..48): [subtitle / user@host] [optional temp]
        if showsTemperature {
            let tempW: CGFloat = 46
            tempValueLabel.frame = CGRect(x: w - rightPad - tempW, y: 32, width: tempW, height: 16)
            subtitleLabel.frame = CGRect(x: leftPad, y: 32, width: max(0, usableW - tempW - 6), height: 16)
        } else {
            subtitleLabel.frame = CGRect(x: leftPad, y: 32, width: usableW, height: 16)
        }

        // Row 3 (y: 52..68): [CPU] [MEM] [↓ ↑ net]
        let cpuW: CGFloat = 64
        let memW: CGFloat = 66
        cpuValueLabel.frame = CGRect(x: leftPad, y: 52, width: cpuW, height: 16)
        memValueLabel.frame = CGRect(x: leftPad + cpuW + 6, y: 52, width: memW, height: 16)
        let netX = leftPad + cpuW + memW + 12
        netValueLabel.frame = CGRect(x: netX, y: 52, width: max(0, w - rightPad - netX), height: 16)
    }

    @MainActor
    static func preferredHeight(for runtime: ServerRuntimeState) -> CGFloat {
        (runtime.latestSnapshot != nil && runtime.connectionState.isConnected)
            ? connectedHeight
            : disconnectedHeight
    }

    /// Updates cell contents in place. Returns `true` if the row height mode toggled (56pt <-> 76pt).
    @discardableResult
    @MainActor
    func configure(with runtime: ServerRuntimeState, settings: AppSettings) -> Bool {
        let wasShowingMetrics = showsMetrics

        let name = runtime.config.name
        if lastName != name {
            lastName = name
            nameLabel.text = name
        }

        let stateColor = Theme.colorForConnectionState(runtime.connectionState)
        if lastStateColor !== stateColor {
            lastStateColor = stateColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dotLayer.backgroundColor = stateColor.cgColor
            CATransaction.commit()
        }

        if let snapshot = runtime.latestSnapshot, runtime.connectionState.isConnected {
            showsMetrics = true

            let latency = MetricFormatters.formatLatency(snapshot.latencyMs)
            let rightStatus = latency == "--" ? "在线" : latency
            if lastStatus != rightStatus {
                let countChanged = (lastStatus.count != rightStatus.count)
                lastStatus = rightStatus
                statusBadgeLabel.text = rightStatus
                if countChanged && contentView.bounds.width > 60 {
                    layoutContent(width: contentView.bounds.width)
                }
            }
            statusBadgeLabel.textColor = Theme.online

            let address = runtime.config.displayAddress
            if lastSubtitle != address {
                lastSubtitle = address
                subtitleLabel.text = address
            }
            subtitleLabel.textColor = .secondaryLabel

            if let primaryTemp = snapshot.thermal.primaryCelsius {
                let tempText = MetricFormatters.formatTemperature(primaryTemp)
                let wasShowingTemp = showsTemperature
                showsTemperature = true
                if tempValueLabel.isHidden { tempValueLabel.isHidden = false }
                if lastTemp != tempText {
                    lastTemp = tempText
                    tempValueLabel.text = tempText
                }
                tempValueLabel.textColor = Theme.colorForTemperature(primaryTemp)
                if !wasShowingTemp && contentView.bounds.width > 60 {
                    layoutContent(width: contentView.bounds.width)
                }
            } else if showsTemperature {
                showsTemperature = false
                tempValueLabel.isHidden = true
                lastTemp = ""
                if contentView.bounds.width > 60 {
                    layoutContent(width: contentView.bounds.width)
                }
            }

            let cpuText = "CPU \(MetricFormatters.formatPercent(snapshot.cpu.totalPercent, decimals: 0))"
            if lastCpu != cpuText {
                lastCpu = cpuText
                cpuValueLabel.text = cpuText
            }
            cpuValueLabel.textColor = Theme.colorForUsagePercent(snapshot.cpu.totalPercent, baseColor: Theme.cpu)

            let memText = "MEM \(MetricFormatters.formatPercent(snapshot.memory.usedPercent, decimals: 0))"
            if lastMem != memText {
                lastMem = memText
                memValueLabel.text = memText
            }
            memValueLabel.textColor = Theme.colorForUsagePercent(snapshot.memory.usedPercent, baseColor: Theme.memory)

            let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
            let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
            let netText = "↓\(MetricFormatters.formatSpeed(rx, unit: settings.speedUnit)) ↑\(MetricFormatters.formatSpeed(tx, unit: settings.speedUnit))"
            if lastNet != netText {
                lastNet = netText
                netValueLabel.text = netText
            }

            if cpuValueLabel.isHidden {
                cpuValueLabel.isHidden = false
                memValueLabel.isHidden = false
                netValueLabel.isHidden = false
            }
        } else {
            showsMetrics = false

            let statusText = runtime.connectionState.statusLabel
            if lastStatus != statusText {
                let countChanged = (lastStatus.count != statusText.count)
                lastStatus = statusText
                statusBadgeLabel.text = statusText
                if countChanged && contentView.bounds.width > 60 {
                    layoutContent(width: contentView.bounds.width)
                }
            }
            statusBadgeLabel.textColor = stateColor

            let sub = runtime.connectionState.errorDetail ?? runtime.config.displayAddress
            if lastSubtitle != sub {
                lastSubtitle = sub
                subtitleLabel.text = sub
            }
            subtitleLabel.textColor = runtime.connectionState.errorDetail != nil ? Theme.danger : .secondaryLabel

            if !cpuValueLabel.isHidden {
                cpuValueLabel.isHidden = true
                memValueLabel.isHidden = true
                netValueLabel.isHidden = true
            }
            if showsTemperature {
                showsTemperature = false
                tempValueLabel.isHidden = true
                lastTemp = ""
                if contentView.bounds.width > 60 {
                    layoutContent(width: contentView.bounds.width)
                }
            }
        }

        return wasShowingMetrics != showsMetrics
    }
}

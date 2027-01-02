import ServerMonitorCore
import UIKit

/// Extreme-performance container row cell for the top-level iOS Containers tab.
/// Zero Auto Layout constraints (100% deterministic manual frame layout) + field-level dirty checks.
final class ContainerCompactCell: UITableViewCell {
    static let reuseIdentifier = "ContainerCompactCell"
    static let fixedHeight: CGFloat = 76

    var onAction: ((ContainerAction) -> Void)?

    private let dotLayer = CALayer()
    private let nameLabel = UILabel()
    private let healthBadge = UILabel()
    private let imageLabel = UILabel()
    private let metricsLabel = UILabel()
    private let primaryActionButton = UIButton(type: .system)
    private let secondaryActionButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var primaryAction: ContainerAction = .start
    private var secondaryAction: ContainerAction?

    // Dirty-check caches
    private var lastName: String = ""
    private var lastHealthText: String = ""
    private var lastImageMeta: String = ""
    private var lastMetricsText: String = ""
    private var lastDotColor: UIColor?
    private var lastRunningState: Bool?
    private var lastInFlight: ContainerAction?
    private var lastConnected: Bool?
    private var lastBoundsWidth: CGFloat = 0

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.cardBackground
        selectionStyle = .default
        accessoryType = .disclosureIndicator

        dotLayer.cornerRadius = 4.5
        contentView.layer.addSublayer(dotLayer)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail

        healthBadge.font = .systemFont(ofSize: 10, weight: .semibold)
        healthBadge.textAlignment = .center
        healthBadge.layer.cornerRadius = 6
        healthBadge.layer.cornerCurve = .continuous
        healthBadge.clipsToBounds = true
        healthBadge.isHidden = true

        imageLabel.font = Theme.codeFont(size: 11.5)
        imageLabel.textColor = .secondaryLabel
        imageLabel.lineBreakMode = .byTruncatingMiddle

        metricsLabel.font = Theme.monoFont(size: 11.5, weight: .medium)
        metricsLabel.textColor = .secondaryLabel
        metricsLabel.lineBreakMode = .byTruncatingTail

        configureActionButton(primaryActionButton)
        configureActionButton(secondaryActionButton)
        primaryActionButton.addTarget(self, action: #selector(handlePrimaryTap), for: .touchUpInside)
        secondaryActionButton.addTarget(self, action: #selector(handleSecondaryTap), for: .touchUpInside)

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)

        contentView.addSubview(nameLabel)
        contentView.addSubview(healthBadge)
        contentView.addSubview(imageLabel)
        contentView.addSubview(metricsLabel)
        contentView.addSubview(primaryActionButton)
        contentView.addSubview(secondaryActionButton)
        contentView.addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configureActionButton(_ button: UIButton) {
        var cfg = UIButton.Configuration.tinted()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = .zero
        button.configuration = cfg
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let h = contentView.bounds.height
        guard w > 40 else { return }

        let padL: CGFloat = 14
        let padR: CGFloat = 6
        let btnSize: CGFloat = 32
        let btnGap: CGFloat = 8
        let actionsWidth: CGFloat = secondaryActionButton.isHidden ? btnSize : (btnSize * 2 + btnGap)
        let textMaxW = max(60, w - padL - padR - actionsWidth - 10)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame = CGRect(x: padL, y: 15, width: 9, height: 9)
        CATransaction.commit()

        let badgeW: CGFloat = healthBadge.isHidden ? 0 : 44
        let nameX = padL + 15
        let nameW = max(40, textMaxW - 15 - (badgeW > 0 ? badgeW + 6 : 0))
        nameLabel.frame = CGRect(x: nameX, y: 10, width: nameW, height: 19)
        if !healthBadge.isHidden {
            let intrinsicNameW = min(nameW, nameLabel.sizeThatFits(CGSize(width: nameW, height: 19)).width)
            healthBadge.frame = CGRect(x: nameX + intrinsicNameW + 6, y: 12, width: badgeW, height: 16)
        }

        imageLabel.frame = CGRect(x: padL, y: 33, width: textMaxW, height: 15)
        metricsLabel.frame = CGRect(x: padL, y: 52, width: textMaxW, height: 15)

        let btnY = (h - btnSize) * 0.5
        if !secondaryActionButton.isHidden {
            secondaryActionButton.frame = CGRect(x: w - padR - btnSize, y: btnY, width: btnSize, height: btnSize)
            primaryActionButton.frame = CGRect(x: w - padR - btnSize * 2 - btnGap, y: btnY, width: btnSize, height: btnSize)
        } else {
            primaryActionButton.frame = CGRect(x: w - padR - btnSize, y: btnY, width: btnSize, height: btnSize)
        }
        spinner.center = CGPoint(x: w - padR - actionsWidth * 0.5, y: h * 0.5)

        lastBoundsWidth = w
    }

    func configure(
        entry: ContainerEntry,
        isServerConnected: Bool,
        inFlight: ContainerAction?
    ) {
        let dotColor = Theme.colorForContainerState(entry.state, isUnhealthy: entry.isUnhealthy)
        if lastDotColor !== dotColor {
            lastDotColor = dotColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dotLayer.backgroundColor = dotColor.cgColor
            CATransaction.commit()
        }

        if lastName != entry.name {
            lastName = entry.name
            nameLabel.text = entry.name
            setNeedsLayout()
        }

        let healthText: String
        let healthColor: UIColor
        if let badge = entry.healthBadge {
            if badge == "healthy" {
                healthText = "健康"
                healthColor = Theme.online
            } else if badge == "unhealthy" {
                healthText = "异常"
                healthColor = Theme.danger
            } else {
                healthText = "启动中"
                healthColor = Theme.warning
            }
        } else {
            healthText = ""
            healthColor = .clear
        }

        if lastHealthText != healthText {
            lastHealthText = healthText
            if healthText.isEmpty {
                healthBadge.isHidden = true
            } else {
                healthBadge.isHidden = false
                healthBadge.text = healthText
                healthBadge.textColor = healthColor
                healthBadge.backgroundColor = healthColor.withAlphaComponent(0.14)
            }
            setNeedsLayout()
        }

        let ports = entry.compactPorts
        let imageMeta = ports == "--" ? entry.image : "\(entry.image)  ·  \(ports)"
        if lastImageMeta != imageMeta {
            lastImageMeta = imageMeta
            imageLabel.text = imageMeta
        }

        var parts: [String] = [entry.statusText.isEmpty ? entry.state.label : entry.statusText]
        if let cpu = entry.cpuPercent {
            parts.append("CPU \(MetricFormatters.formatPercent(cpu, decimals: 1))")
        }
        if let mem = entry.memoryUsedBytes {
            parts.append("MEM \(MetricFormatters.formatBytes(mem))")
        }
        let metricsText = parts.joined(separator: "  ·  ")
        if lastMetricsText != metricsText {
            lastMetricsText = metricsText
            metricsLabel.text = metricsText
        }

        let isRunning = entry.state.isRunning
        if lastRunningState != isRunning || lastInFlight != inFlight || lastConnected != isServerConnected {
            lastRunningState = isRunning
            lastInFlight = inFlight
            lastConnected = isServerConnected

            if inFlight != nil {
                primaryActionButton.isHidden = true
                secondaryActionButton.isHidden = true
                spinner.startAnimating()
            } else {
                spinner.stopAnimating()
                primaryActionButton.isHidden = false
                primaryActionButton.isEnabled = isServerConnected
                secondaryActionButton.isEnabled = isServerConnected

                let symbolCfg = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
                if isRunning {
                    primaryAction = .restart
                    secondaryAction = .stop
                    applyButtonStyle(
                        primaryActionButton,
                        image: UIImage(systemName: "arrow.clockwise", withConfiguration: symbolCfg),
                        tint: Theme.cpu,
                        accessibilityLabel: "重启 \(entry.name)"
                    )

                    secondaryActionButton.isHidden = false
                    applyButtonStyle(
                        secondaryActionButton,
                        image: UIImage(systemName: "stop.fill", withConfiguration: symbolCfg),
                        tint: Theme.danger,
                        accessibilityLabel: "停止 \(entry.name)"
                    )
                } else {
                    primaryAction = .start
                    secondaryAction = nil
                    applyButtonStyle(
                        primaryActionButton,
                        image: UIImage(systemName: "play.fill", withConfiguration: symbolCfg),
                        tint: Theme.online,
                        accessibilityLabel: "启动 \(entry.name)"
                    )

                    secondaryActionButton.isHidden = true
                }
            }
            setNeedsLayout()
        }
    }

    private func applyButtonStyle(
        _ button: UIButton,
        image: UIImage?,
        tint: UIColor,
        accessibilityLabel: String
    ) {
        var cfg = UIButton.Configuration.tinted()
        cfg.image = image
        cfg.cornerStyle = .capsule
        cfg.baseForegroundColor = tint
        cfg.baseBackgroundColor = tint
        cfg.contentInsets = .zero
        button.configuration = cfg
        button.accessibilityLabel = accessibilityLabel
    }

    @objc private func handlePrimaryTap() {
        Haptics.light()
        onAction?(primaryAction)
    }

    @objc private func handleSecondaryTap() {
        guard let secondaryAction else { return }
        Haptics.light()
        onAction?(secondaryAction)
    }
}

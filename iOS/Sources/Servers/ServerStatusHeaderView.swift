import UIKit

/// Pure manual-frame status header strip with deterministic height (ZERO `systemLayoutSizeFitting`).
final class ServerStatusHeaderView: UIView {
    static let normalHeight: CGFloat = 52
    static let demoHeight: CGFloat = 94

    private let onlinePill = StatusPillView(color: Theme.online, title: "在线")
    private let reconnectingPill = StatusPillView(color: Theme.warning, title: "连接中")
    private let offlinePill = StatusPillView(color: Theme.offline, title: "离线")

    private let demoBanner = UIView()
    private let demoLabel = UILabel()
    private let exitDemoButton = UIButton(type: .system)
    private var isDemoMode = false
    private var lastBoundsSize: CGSize = .zero

    var onExitDemoMode: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        addSubview(onlinePill)
        addSubview(reconnectingPill)
        addSubview(offlinePill)

        demoBanner.backgroundColor = UIColor.systemIndigo.withAlphaComponent(0.14)
        demoBanner.layer.cornerRadius = 12
        demoBanner.layer.cornerCurve = .continuous
        demoBanner.isHidden = true
        addSubview(demoBanner)

        demoLabel.text = "当前为演示模式（模拟实时数据）"
        demoLabel.font = .systemFont(ofSize: 12, weight: .medium)
        demoLabel.textColor = .systemIndigo
        demoBanner.addSubview(demoLabel)

        var exitConfig = UIButton.Configuration.plain()
        exitConfig.title = "退出"
        exitConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        exitConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        exitDemoButton.configuration = exitConfig
        exitDemoButton.tintColor = .systemIndigo
        exitDemoButton.addTarget(self, action: #selector(handleExitDemo), for: .touchUpInside)
        demoBanner.addSubview(exitDemoButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func preferredHeight(isDemoMode: Bool) -> CGFloat {
        isDemoMode ? demoHeight : normalHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 40, size != lastBoundsSize else { return }
        lastBoundsSize = size

        let pad: CGFloat = 16
        let gap: CGFloat = 8
        let pillW = (size.width - pad * 2 - gap * 2) / 3.0
        let pillH: CGFloat = 36

        onlinePill.frame = CGRect(x: pad, y: 8, width: pillW, height: pillH)
        reconnectingPill.frame = CGRect(x: pad + pillW + gap, y: 8, width: pillW, height: pillH)
        offlinePill.frame = CGRect(x: pad + (pillW + gap) * 2, y: 8, width: pillW, height: pillH)

        let bannerW = size.width - pad * 2
        demoBanner.frame = CGRect(x: pad, y: 52, width: bannerW, height: 34)
        let btnW: CGFloat = 52
        exitDemoButton.frame = CGRect(x: bannerW - btnW - 6, y: 3, width: btnW, height: 28)
        demoLabel.frame = CGRect(x: 12, y: 0, width: max(0, bannerW - btnW - 22), height: 34)
    }

    func update(online: Int, reconnecting: Int, offline: Int, isDemoMode: Bool) {
        onlinePill.setCount(online)
        reconnectingPill.setCount(reconnecting)
        offlinePill.setCount(offline)
        if self.isDemoMode != isDemoMode {
            self.isDemoMode = isDemoMode
            demoBanner.isHidden = !isDemoMode
        }
    }

    @objc private func handleExitDemo() {
        onExitDemoMode?()
    }
}

private final class StatusPillView: UIView {
    private let dotLayer = CALayer()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private var lastCount: Int = -1
    private var lastSize: CGSize = .zero

    init(color: UIColor, title: String) {
        super.init(frame: .zero)
        backgroundColor = Theme.cardBackground
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = hairlineWidth
        layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor
        }

        dotLayer.backgroundColor = color.cgColor
        dotLayer.cornerRadius = 4
        layer.addSublayer(dotLayer)

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        addSubview(titleLabel)

        countLabel.text = "0"
        countLabel.font = Theme.monoFont(size: 16, weight: .bold)
        countLabel.textColor = .label
        countLabel.textAlignment = .right
        addSubview(countLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 20, size != lastSize else { return }
        lastSize = size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame = CGRect(x: 10, y: (size.height - 8) * 0.5, width: 8, height: 8)
        CATransaction.commit()

        let countW: CGFloat = 34
        countLabel.frame = CGRect(x: size.width - countW - 10, y: 0, width: countW, height: size.height)
        titleLabel.frame = CGRect(x: 23, y: 0, width: max(0, size.width - countW - 35), height: size.height)
    }

    func setCount(_ count: Int) {
        guard lastCount != count else { return }
        lastCount = count
        countLabel.text = "\(count)"
    }
}

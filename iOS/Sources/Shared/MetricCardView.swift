import UIKit

/// Reusable rounded card container with pure manual-frame header (eliminates 2 nested `UIStackView`s per card).
final class MetricCardView: UIView {
    private static let iconConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    private static let headerHeight: CGFloat = 22

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let trailingLabel = UILabel()
    let contentStack = UIStackView()

    private var lastTitle: String
    private var lastTrailing: String?
    private var lastBoundsWidth: CGFloat = 0

    init(title: String, systemImage: String, accentColor: UIColor = .tintColor) {
        self.lastTitle = title
        super.init(frame: .zero)
        applyCardChrome()

        iconView.image = UIImage(systemName: systemImage, withConfiguration: Self.iconConfig)
        iconView.tintColor = accentColor
        iconView.contentMode = .scaleAspectFit

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .label

        trailingLabel.font = Theme.monoFont(size: 13, weight: .semibold)
        trailingLabel.textColor = .secondaryLabel
        trailingLabel.textAlignment = .right
        trailingLabel.isHidden = true

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(trailingLabel)

        contentStack.axis = .vertical
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        let pad = Theme.cardPadding
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: pad + Self.headerHeight + 10),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 40, abs(w - lastBoundsWidth) > 0.25 else { return }
        lastBoundsWidth = w
        layoutHeader(width: w)
    }

    private func layoutHeader(width: CGFloat) {
        let pad = Theme.cardPadding
        let h = Self.headerHeight
        iconView.frame = CGRect(x: pad, y: pad + 1, width: 18, height: h - 2)
        let trailingW: CGFloat = trailingLabel.isHidden ? 0 : min(140, ceil(trailingLabel.sizeThatFits(CGSize(width: 140, height: h)).width))
        trailingLabel.frame = CGRect(x: width - pad - trailingW, y: pad, width: trailingW, height: h)
        let titleX = pad + 26
        let titleW = max(0, width - pad - trailingW - (trailingW > 0 ? 8 : 0) - titleX)
        titleLabel.frame = CGRect(x: titleX, y: pad, width: titleW, height: h)
    }

    func setTrailingText(_ text: String?, color: UIColor = .secondaryLabel) {
        let shouldHide = (text == nil || text?.isEmpty == true)
        let textChanged = (lastTrailing != text)
        let hiddenChanged = (trailingLabel.isHidden != shouldHide)

        trailingLabel.textColor = color
        if textChanged {
            let countChanged = (lastTrailing?.count != text?.count)
            lastTrailing = text
            trailingLabel.text = text
            if (countChanged || hiddenChanged) && bounds.width > 40 {
                trailingLabel.isHidden = shouldHide
                layoutHeader(width: bounds.width)
                return
            }
        }
        if hiddenChanged {
            trailingLabel.isHidden = shouldHide
            if bounds.width > 40 {
                layoutHeader(width: bounds.width)
            }
        }
    }

    func setTitle(_ title: String) {
        guard lastTitle != title else { return }
        lastTitle = title
        titleLabel.text = title
    }
}

/// Ultra-fast single-line key-value row using pure manual frame layout (ZERO internal Auto Layout constraints).
final class KeyValueRowView: UIView {
    private let keyLabel = UILabel()
    private let valueLabel = UILabel()
    private var lastKey: String
    private var lastValue: String
    private var lastBoundsWidth: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 18)
    }

    init(key: String, value: String = "--", monospacedValue: Bool = false) {
        self.lastKey = key
        self.lastValue = value
        super.init(frame: .zero)

        keyLabel.text = key
        keyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        keyLabel.textColor = .secondaryLabel
        keyLabel.lineBreakMode = .byTruncatingTail

        valueLabel.text = value
        valueLabel.font = monospacedValue ? Theme.monoFont(size: 13, weight: .medium) : .systemFont(ofSize: 13, weight: .medium)
        valueLabel.textColor = .label
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle

        addSubview(keyLabel)
        addSubview(valueLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 0, abs(w - lastBoundsWidth) > 0.25 else { return }
        lastBoundsWidth = w
        layoutLabels(width: w, height: bounds.height)
    }

    private func layoutLabels(width w: CGFloat, height h: CGFloat) {
        let keyFit = min(ceil(keyLabel.sizeThatFits(CGSize(width: w * 0.55, height: h)).width), w * 0.55)
        keyLabel.frame = CGRect(x: 0, y: 0, width: keyFit, height: h)
        let valX = keyFit + 10
        valueLabel.frame = CGRect(x: valX, y: 0, width: max(0, w - valX), height: h)
    }

    func setKey(_ key: String) {
        guard lastKey != key else { return }
        lastKey = key
        keyLabel.text = key
        if bounds.width > 0 {
            layoutLabels(width: bounds.width, height: bounds.height)
        }
    }

    func setValue(_ value: String, color: UIColor = .label) {
        if lastValue != value {
            lastValue = value
            valueLabel.text = value
        }
        valueLabel.textColor = color
    }
}

/// Zero-constraint-churn progress bar using pure manual frame layout + direct `CALayer` track/fill.
final class MetricProgressBarView: UIView {
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let barHeight: CGFloat

    private var lastTitle: String = ""
    private var lastDetail: String = ""
    private var progress: CGFloat = 0
    private var fillColor: UIColor = Theme.cpu
    private var lastFillWidth: CGFloat = -1
    private var lastBoundsSize: CGSize = .zero

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 18 + 5 + barHeight)
    }

    init(title: String = "", barHeight: CGFloat = 6) {
        self.barHeight = barHeight
        self.lastTitle = title
        super.init(frame: .zero)

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingMiddle

        detailLabel.font = Theme.monoFont(size: 12, weight: .medium)
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .right

        addSubview(titleLabel)
        addSubview(detailLabel)

        trackLayer.backgroundColor = UIColor.tertiarySystemFill.cgColor
        trackLayer.cornerRadius = barHeight / 2
        trackLayer.masksToBounds = true
        layer.addSublayer(trackLayer)

        fillLayer.backgroundColor = fillColor.cgColor
        fillLayer.cornerRadius = barHeight / 2
        trackLayer.addSublayer(fillLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.trackLayer.backgroundColor = UIColor.tertiarySystemFill.cgColor
            self.fillLayer.backgroundColor = self.fillColor.cgColor
            CATransaction.commit()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 0 else { return }

        if lastBoundsSize != bounds.size {
            lastBoundsSize = bounds.size
            let labelH: CGFloat = 18
            let detailW = min(ceil(detailLabel.sizeThatFits(CGSize(width: w * 0.6, height: labelH)).width), w * 0.6)
            detailLabel.frame = CGRect(x: w - detailW, y: 0, width: detailW, height: labelH)
            titleLabel.frame = CGRect(x: 0, y: 0, width: max(0, w - detailW - 8), height: labelH)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackLayer.frame = CGRect(x: 0, y: labelH + 5, width: w, height: barHeight)
            lastFillWidth = w * progress
            fillLayer.frame = CGRect(x: 0, y: 0, width: lastFillWidth, height: barHeight)
            CATransaction.commit()
        }
    }

    func configure(title: String, detail: String, percent: Double, tintColor: UIColor) {
        var detailWidthMayChange = false
        if lastTitle != title {
            lastTitle = title
            titleLabel.text = title
        }
        if lastDetail != detail {
            detailWidthMayChange = (lastDetail.count != detail.count)
            lastDetail = detail
            detailLabel.text = detail
        }

        if detailWidthMayChange && bounds.width > 0 {
            let w = bounds.width
            let labelH: CGFloat = 18
            let detailW = min(ceil(detailLabel.sizeThatFits(CGSize(width: w * 0.6, height: labelH)).width), w * 0.6)
            detailLabel.frame = CGRect(x: w - detailW, y: 0, width: detailW, height: labelH)
            titleLabel.frame = CGRect(x: 0, y: 0, width: max(0, w - detailW - 8), height: labelH)
        }

        let clamped = CGFloat(min(100.0, max(0.0, percent)) / 100.0)
        let colorChanged = (fillColor !== tintColor)
        fillColor = tintColor
        let newWidth = bounds.width * clamped
        let widthChanged = abs(newWidth - lastFillWidth) > 0.25
        progress = clamped

        guard widthChanged || colorChanged else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if widthChanged && bounds.width > 0 {
            lastFillWidth = newWidth
            fillLayer.frame = CGRect(x: 0, y: 0, width: newWidth, height: barHeight)
        }
        if colorChanged {
            fillLayer.backgroundColor = tintColor.cgColor
        }
        CATransaction.commit()
    }
}

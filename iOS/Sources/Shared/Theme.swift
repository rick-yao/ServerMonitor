import ServerMonitorCore
import UIKit

enum Theme {
    // MARK: - Surfaces
    static let pageBackground = UIColor.systemGroupedBackground
    static let cardBackground = UIColor.secondarySystemGroupedBackground
    static let elevatedBackground = UIColor.tertiarySystemGroupedBackground
    static let separator = UIColor.separator

    // MARK: - Semantic Metric Colors
    static let cpu = UIColor.systemBlue
    static let cpuUser = UIColor.systemBlue
    static let cpuSystem = UIColor.systemOrange
    static let cpuIowait = UIColor.systemPink
    static let memory = UIColor.systemPurple
    static let swap = UIColor.systemIndigo
    static let networkRx = UIColor.systemCyan
    static let networkTx = UIColor.systemOrange
    static let disk = UIColor.systemTeal
    static let gpu = UIColor.systemGreen
    static let thermal = UIColor.systemOrange

    // MARK: - Status Colors
    static let online = UIColor.systemGreen
    static let warning = UIColor.systemOrange
    static let danger = UIColor.systemRed
    static let offline = UIColor.secondaryLabel

    // MARK: - Metrics & Layout
    static let cardCornerRadius: CGFloat = 16
    static let smallCornerRadius: CGFloat = 10
    static let pagePadding: CGFloat = 16
    static let cardPadding: CGFloat = 14
    static let cardSpacing: CGFloat = 12

    // MARK: - Typography
    static func monoFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func codeFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func colorForUsagePercent(_ percent: Double, baseColor: UIColor) -> UIColor {
        if percent >= 90 { return danger }
        if percent >= 75 { return warning }
        return baseColor
    }

    static func colorForTemperature(_ celsius: Double) -> UIColor {
        if celsius >= 80 { return danger }
        if celsius >= 65 { return warning }
        return UIColor.systemTeal
    }

    static func colorForConnectionState(_ state: ServerConnectionState) -> UIColor {
        switch state {
        case .connected:
            return online
        case .connecting, .reconnecting, .awaitingHostKey:
            return warning
        case .failed:
            return danger
        case .disconnected:
            return offline
        }
    }

    static func colorForContainerState(_ state: ContainerState, isUnhealthy: Bool) -> UIColor {
        if isUnhealthy || state.isAbnormal { return danger }
        switch state {
        case .running: return online
        case .paused: return warning
        default: return offline
        }
    }
}

@MainActor
enum Haptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

extension UIView {
    var hairlineWidth: CGFloat {
        1.0 / max(traitCollection.displayScale, 1.0)
    }

    func applyCardChrome() {
        backgroundColor = Theme.cardBackground
        layer.cornerRadius = Theme.cardCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = hairlineWidth
        layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
    }
}

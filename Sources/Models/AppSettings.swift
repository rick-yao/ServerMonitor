import Foundation
import Observation

/// Global sampling interval in seconds.
enum RefreshInterval: Int, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case oneSecond = 1
    case twoSeconds = 2
    case fiveSeconds = 5

    var id: Int { rawValue }

    var label: String {
        "\(rawValue) 秒"
    }

    var shortLabel: String {
        "\(rawValue)s"
    }

    var timeInterval: TimeInterval {
        TimeInterval(rawValue)
    }
}

/// Network speed display unit.
enum SpeedUnit: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case bytesPerSec
    case bitsPerSec

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bytesPerSec:
            return "字节（KB/s, MB/s）"
        case .bitsPerSec:
            return "比特（Kbps, Mbps）"
        }
    }
}

/// Time window displayed on in-memory ring-buffer trend charts.
enum ChartTimeRange: Int, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .oneMinute:
            return "1 分钟"
        case .fiveMinutes:
            return "5 分钟"
        case .fifteenMinutes:
            return "15 分钟"
        }
    }

    var shortLabel: String {
        switch self {
        case .oneMinute:
            return "1m"
        case .fiveMinutes:
            return "5m"
        case .fifteenMinutes:
            return "15m"
        }
    }

    var seconds: TimeInterval {
        TimeInterval(rawValue)
    }
}

/// Metric rendered next to the menu bar icon.
enum PinnedMenuBarMetric: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case iconOnly
    case cpu
    case network

    var id: String { rawValue }

    var label: String {
        switch self {
        case .iconOnly:
            return "仅显示图标"
        case .cpu:
            return "CPU 使用率"
        case .network:
            return "实时网速"
        }
    }
}

/// User preferences persisted in `UserDefaults`.
@Observable
@MainActor
final class AppSettings {
    private enum Keys {
        static let refreshInterval = "sm.refreshInterval"
        static let speedUnit = "sm.speedUnit"
        static let chartTimeRange = "sm.chartTimeRange"
        static let showMenuBarIcon = "sm.showMenuBarIcon"
        static let pinnedMenuBarServerID = "sm.pinnedMenuBarServerID"
        static let pinnedMenuBarMetric = "sm.pinnedMenuBarMetric"
        static let keepRunningOnWindowClose = "sm.keepRunningOnWindowClose"
        static let showVirtualNetworkInterfaces = "sm.showVirtualNetworkInterfaces"
        static let showAllDiskMounts = "sm.showAllDiskMounts"
        static let demoModeEnabled = "sm.demoModeEnabled"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var refreshInterval: RefreshInterval {
        didSet { defaults.set(refreshInterval.rawValue, forKey: Keys.refreshInterval) }
    }

    var speedUnit: SpeedUnit {
        didSet { defaults.set(speedUnit.rawValue, forKey: Keys.speedUnit) }
    }

    var chartTimeRange: ChartTimeRange {
        didSet { defaults.set(chartTimeRange.rawValue, forKey: Keys.chartTimeRange) }
    }

    var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) }
    }

    var pinnedMenuBarServerID: UUID? {
        didSet {
            if let id = pinnedMenuBarServerID {
                defaults.set(id.uuidString, forKey: Keys.pinnedMenuBarServerID)
            } else {
                defaults.removeObject(forKey: Keys.pinnedMenuBarServerID)
            }
        }
    }

    var pinnedMenuBarMetric: PinnedMenuBarMetric {
        didSet { defaults.set(pinnedMenuBarMetric.rawValue, forKey: Keys.pinnedMenuBarMetric) }
    }

    var keepRunningOnWindowClose: Bool {
        didSet { defaults.set(keepRunningOnWindowClose, forKey: Keys.keepRunningOnWindowClose) }
    }

    var showVirtualNetworkInterfaces: Bool {
        didSet { defaults.set(showVirtualNetworkInterfaces, forKey: Keys.showVirtualNetworkInterfaces) }
    }

    var showAllDiskMounts: Bool {
        didSet { defaults.set(showAllDiskMounts, forKey: Keys.showAllDiskMounts) }
    }

    var demoModeEnabled: Bool {
        didSet { defaults.set(demoModeEnabled, forKey: Keys.demoModeEnabled) }
    }

    init(
        defaults: UserDefaults = .standard,
        launchArguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        self.defaults = defaults

        let storedInterval = defaults.integer(forKey: Keys.refreshInterval)
        self.refreshInterval = RefreshInterval(rawValue: storedInterval) ?? .twoSeconds

        if let rawUnit = defaults.string(forKey: Keys.speedUnit),
           let unit = SpeedUnit(rawValue: rawUnit) {
            self.speedUnit = unit
        } else {
            self.speedUnit = .bytesPerSec
        }

        let storedRange = defaults.integer(forKey: Keys.chartTimeRange)
        self.chartTimeRange = ChartTimeRange(rawValue: storedRange) ?? .fiveMinutes

        if defaults.object(forKey: Keys.showMenuBarIcon) != nil {
            self.showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        } else {
            self.showMenuBarIcon = true
        }

        if let uuidString = defaults.string(forKey: Keys.pinnedMenuBarServerID) {
            self.pinnedMenuBarServerID = UUID(uuidString: uuidString)
        } else {
            self.pinnedMenuBarServerID = nil
        }

        if let rawMetric = defaults.string(forKey: Keys.pinnedMenuBarMetric),
           let metric = PinnedMenuBarMetric(rawValue: rawMetric) {
            self.pinnedMenuBarMetric = metric
        } else {
            self.pinnedMenuBarMetric = .iconOnly
        }

        if defaults.object(forKey: Keys.keepRunningOnWindowClose) != nil {
            self.keepRunningOnWindowClose = defaults.bool(forKey: Keys.keepRunningOnWindowClose)
        } else {
            self.keepRunningOnWindowClose = true
        }

        self.showVirtualNetworkInterfaces = defaults.bool(forKey: Keys.showVirtualNetworkInterfaces)
        self.showAllDiskMounts = defaults.bool(forKey: Keys.showAllDiskMounts)

        let cliDemo = launchArguments.contains("--demo")
        self.demoModeEnabled = cliDemo || defaults.bool(forKey: Keys.demoModeEnabled)
    }
}

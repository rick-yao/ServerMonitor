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
        static let monitorLocalHost = "sm.monitorLocalHost"
        static let sidebarWidth = "sm.sidebarWidth"
        static let demoModeEnabled = "sm.demoModeEnabled"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isReloadingFromDefaults: Bool = false
    @ObservationIgnored var onSettingsDidChange: (() -> Void)?

    private func notifyDidChange() {
        guard !isReloadingFromDefaults else { return }
        onSettingsDidChange?()
    }

    var refreshInterval: RefreshInterval {
        didSet {
            defaults.set(refreshInterval.rawValue, forKey: Keys.refreshInterval)
            notifyDidChange()
        }
    }

    var speedUnit: SpeedUnit {
        didSet {
            defaults.set(speedUnit.rawValue, forKey: Keys.speedUnit)
            notifyDidChange()
        }
    }

    var chartTimeRange: ChartTimeRange {
        didSet {
            defaults.set(chartTimeRange.rawValue, forKey: Keys.chartTimeRange)
            notifyDidChange()
        }
    }

    var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            notifyDidChange()
        }
    }

    var pinnedMenuBarServerID: UUID? {
        didSet {
            if let id = pinnedMenuBarServerID {
                defaults.set(id.uuidString, forKey: Keys.pinnedMenuBarServerID)
            } else {
                defaults.removeObject(forKey: Keys.pinnedMenuBarServerID)
            }
            notifyDidChange()
        }
    }

    var pinnedMenuBarMetric: PinnedMenuBarMetric {
        didSet {
            defaults.set(pinnedMenuBarMetric.rawValue, forKey: Keys.pinnedMenuBarMetric)
            notifyDidChange()
        }
    }

    var keepRunningOnWindowClose: Bool {
        didSet {
            defaults.set(keepRunningOnWindowClose, forKey: Keys.keepRunningOnWindowClose)
            notifyDidChange()
        }
    }

    var showVirtualNetworkInterfaces: Bool {
        didSet {
            defaults.set(showVirtualNetworkInterfaces, forKey: Keys.showVirtualNetworkInterfaces)
            notifyDidChange()
        }
    }

    var showAllDiskMounts: Bool {
        didSet {
            defaults.set(showAllDiskMounts, forKey: Keys.showAllDiskMounts)
            notifyDidChange()
        }
    }

    var monitorLocalHost: Bool {
        didSet {
            defaults.set(monitorLocalHost, forKey: Keys.monitorLocalHost)
            notifyDidChange()
        }
    }

    static let defaultSidebarWidth: Double = 220
    static let minSidebarWidth: Double = 180
    static let maxSidebarWidth: Double = 420

    static func clampSidebarWidth(_ width: Double) -> Double {
        guard width.isFinite else { return defaultSidebarWidth }
        return min(maxSidebarWidth, max(minSidebarWidth, width.rounded()))
    }

    /// Persisted main window sidebar width (written directly to UserDefaults without triggering IPC).
    var sidebarWidth: Double {
        didSet {
            let clamped = Self.clampSidebarWidth(sidebarWidth)
            if sidebarWidth != clamped {
                sidebarWidth = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.sidebarWidth)
        }
    }

    var demoModeEnabled: Bool {
        didSet {
            defaults.set(demoModeEnabled, forKey: Keys.demoModeEnabled)
            notifyDidChange()
        }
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
        self.monitorLocalHost = defaults.bool(forKey: Keys.monitorLocalHost)
        if defaults.object(forKey: Keys.sidebarWidth) != nil {
            self.sidebarWidth = Self.clampSidebarWidth(defaults.double(forKey: Keys.sidebarWidth))
        } else {
            self.sidebarWidth = Self.defaultSidebarWidth
        }

        let cliDemo = launchArguments.contains("--demo")
        self.demoModeEnabled = cliDemo || defaults.bool(forKey: Keys.demoModeEnabled)
    }

    /// Reloads preference values written by the sibling process without re-broadcasting change callbacks.
    func reloadFromDefaults() {
        isReloadingFromDefaults = true
        defer { isReloadingFromDefaults = false }

        let storedInterval = defaults.integer(forKey: Keys.refreshInterval)
        let newInterval = RefreshInterval(rawValue: storedInterval) ?? .twoSeconds
        if refreshInterval != newInterval { refreshInterval = newInterval }

        let newUnit = defaults.string(forKey: Keys.speedUnit).flatMap(SpeedUnit.init(rawValue:)) ?? .bytesPerSec
        if speedUnit != newUnit { speedUnit = newUnit }

        let storedRange = defaults.integer(forKey: Keys.chartTimeRange)
        let newRange = ChartTimeRange(rawValue: storedRange) ?? .fiveMinutes
        if chartTimeRange != newRange { chartTimeRange = newRange }

        let newShowMenuBar = defaults.object(forKey: Keys.showMenuBarIcon) != nil
            ? defaults.bool(forKey: Keys.showMenuBarIcon) : true
        if showMenuBarIcon != newShowMenuBar { showMenuBarIcon = newShowMenuBar }

        let newPinnedID = defaults.string(forKey: Keys.pinnedMenuBarServerID).flatMap(UUID.init(uuidString:))
        if pinnedMenuBarServerID != newPinnedID { pinnedMenuBarServerID = newPinnedID }

        let newMetric = defaults.string(forKey: Keys.pinnedMenuBarMetric).flatMap(PinnedMenuBarMetric.init(rawValue:)) ?? .iconOnly
        if pinnedMenuBarMetric != newMetric { pinnedMenuBarMetric = newMetric }

        let newKeepRunning = defaults.object(forKey: Keys.keepRunningOnWindowClose) != nil
            ? defaults.bool(forKey: Keys.keepRunningOnWindowClose) : true
        if keepRunningOnWindowClose != newKeepRunning { keepRunningOnWindowClose = newKeepRunning }

        let newShowVirtual = defaults.bool(forKey: Keys.showVirtualNetworkInterfaces)
        if showVirtualNetworkInterfaces != newShowVirtual { showVirtualNetworkInterfaces = newShowVirtual }

        let newShowMounts = defaults.bool(forKey: Keys.showAllDiskMounts)
        if showAllDiskMounts != newShowMounts { showAllDiskMounts = newShowMounts }

        let newMonitorLocal = defaults.bool(forKey: Keys.monitorLocalHost)
        if monitorLocalHost != newMonitorLocal { monitorLocalHost = newMonitorLocal }

        if defaults.object(forKey: Keys.sidebarWidth) != nil {
            let newSidebarWidth = Self.clampSidebarWidth(defaults.double(forKey: Keys.sidebarWidth))
            if sidebarWidth != newSidebarWidth { sidebarWidth = newSidebarWidth }
        }

        let newDemo = defaults.bool(forKey: Keys.demoModeEnabled)
        if demoModeEnabled != newDemo { demoModeEnabled = newDemo }
    }
}

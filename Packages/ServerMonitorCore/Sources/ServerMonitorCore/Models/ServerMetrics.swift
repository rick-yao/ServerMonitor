import Foundation
import Observation

// MARK: - Static System Information

/// Static host metadata collected once when an SSH monitoring session connects.
public struct StaticSystemInfo: Codable, Hashable, Sendable {
    public var hostname: String
    public var osName: String
    public var osVersion: String
    public var kernelVersion: String
    public var architecture: String
    public var cpuModel: String
    public var physicalCores: Int
    public var logicalCores: Int
    public var sshTargetHost: String
    public var interfaceIPs: [String]
    public var hasVnstat: Bool
    public var containerRuntime: ContainerRuntimeKind?

    public init(
        hostname: String,
        osName: String,
        osVersion: String,
        kernelVersion: String,
        architecture: String,
        cpuModel: String,
        physicalCores: Int,
        logicalCores: Int,
        sshTargetHost: String,
        interfaceIPs: [String] = [],
        hasVnstat: Bool = false,
        containerRuntime: ContainerRuntimeKind? = nil
    ) {
        self.hostname = hostname
        self.osName = osName
        self.osVersion = osVersion
        self.kernelVersion = kernelVersion
        self.architecture = architecture
        self.cpuModel = cpuModel
        self.physicalCores = physicalCores
        self.logicalCores = logicalCores
        self.sshTargetHost = sshTargetHost
        self.interfaceIPs = interfaceIPs
        self.hasVnstat = hasVnstat
        self.containerRuntime = containerRuntime
    }

    public var osDisplayString: String {
        let trimmedVersion = osVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVersion.isEmpty || osName.contains(trimmedVersion) {
            return osName
        }
        return "\(osName) \(trimmedVersion)"
    }

    public var coreSummary: String {
        if physicalCores > 0 && physicalCores != logicalCores {
            return "\(physicalCores) 核 / \(logicalCores) 线程"
        }
        return "\(max(logicalCores, physicalCores)) 核"
    }
}

// MARK: - CPU Metrics

/// Per-logical-CPU utilization sample.
public struct CoreUsage: Identifiable, Codable, Hashable, Sendable {
    public let id: Int
    public var usagePercent: Double

    public init(id: Int, usagePercent: Double) {
        self.id = id
        self.usagePercent = usagePercent
    }
}

/// CPU utilization breakdown, load averages, and per-core utilization.
public struct CpuMetrics: Codable, Hashable, Sendable {
    public var totalPercent: Double
    public var userPercent: Double
    public var systemPercent: Double
    public var iowaitPercent: Double
    public var idlePercent: Double
    public var load1: Double
    public var load5: Double
    public var load15: Double
    public var perCoreUsage: [CoreUsage]

    public init(
        totalPercent: Double,
        userPercent: Double,
        systemPercent: Double,
        iowaitPercent: Double,
        idlePercent: Double,
        load1: Double,
        load5: Double,
        load15: Double,
        perCoreUsage: [CoreUsage] = []
    ) {
        self.totalPercent = totalPercent
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.iowaitPercent = iowaitPercent
        self.idlePercent = idlePercent
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.perCoreUsage = perCoreUsage
    }

    public static let empty = CpuMetrics(
        totalPercent: 0,
        userPercent: 0,
        systemPercent: 0,
        iowaitPercent: 0,
        idlePercent: 100,
        load1: 0,
        load5: 0,
        load15: 0,
        perCoreUsage: []
    )
}

// MARK: - Memory Metrics

/// RAM & Swap usage derived from `/proc/meminfo`.
public struct MemoryMetrics: Codable, Hashable, Sendable {
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var availableBytes: UInt64
    public var cachedBytes: UInt64
    public var buffersBytes: UInt64
    public var swapTotalBytes: UInt64
    public var swapUsedBytes: UInt64

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        availableBytes: UInt64,
        cachedBytes: UInt64,
        buffersBytes: UInt64,
        swapTotalBytes: UInt64,
        swapUsedBytes: UInt64
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.cachedBytes = cachedBytes
        self.buffersBytes = buffersBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }

    public var availablePercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(availableBytes) / Double(totalBytes)) * 100))
    }

    public var cachedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(cachedBytes) / Double(totalBytes)) * 100))
    }

    public var buffersPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(buffersBytes) / Double(totalBytes)) * 100))
    }

    public var swapUsedPercent: Double {
        guard swapTotalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(swapUsedBytes) / Double(swapTotalBytes)) * 100))
    }

    public var hasSwap: Bool {
        swapTotalBytes > 0
    }

    public static let empty = MemoryMetrics(
        totalBytes: 0,
        usedBytes: 0,
        availableBytes: 0,
        cachedBytes: 0,
        buffersBytes: 0,
        swapTotalBytes: 0,
        swapUsedBytes: 0
    )
}

// MARK: - Network Metrics

/// Real-time throughput and cumulative counters for one Linux network interface.
public struct NetworkInterfaceMetrics: Identifiable, Codable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var isVirtual: Bool
    public var rxBytesPerSec: Double
    public var txBytesPerSec: Double
    public var bootRxBytes: UInt64
    public var bootTxBytes: UInt64
    public var sessionRxBytes: UInt64
    public var sessionTxBytes: UInt64

    public init(
        name: String,
        isVirtual: Bool,
        rxBytesPerSec: Double,
        txBytesPerSec: Double,
        bootRxBytes: UInt64,
        bootTxBytes: UInt64,
        sessionRxBytes: UInt64,
        sessionTxBytes: UInt64
    ) {
        self.name = name
        self.isVirtual = isVirtual
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.bootRxBytes = bootRxBytes
        self.bootTxBytes = bootTxBytes
        self.sessionRxBytes = sessionRxBytes
        self.sessionTxBytes = sessionTxBytes
    }
}

/// Optional historical traffic summary read from `vnstat --json` when installed on the remote host.
public struct VnstatSummary: Codable, Hashable, Sendable {
    public var todayRxBytes: UInt64
    public var todayTxBytes: UInt64
    public var monthRxBytes: UInt64
    public var monthTxBytes: UInt64
    public var interfaceName: String?

    public init(
        todayRxBytes: UInt64,
        todayTxBytes: UInt64,
        monthRxBytes: UInt64,
        monthTxBytes: UInt64,
        interfaceName: String? = nil
    ) {
        self.todayRxBytes = todayRxBytes
        self.todayTxBytes = todayTxBytes
        self.monthRxBytes = monthRxBytes
        self.monthTxBytes = monthTxBytes
        self.interfaceName = interfaceName
    }

    public var todayTotalBytes: UInt64 {
        todayRxBytes &+ todayTxBytes
    }

    public var monthTotalBytes: UInt64 {
        monthRxBytes &+ monthTxBytes
    }
}

/// Aggregated network interface metrics plus optional vnstat daily/monthly totals.
public struct NetworkMetrics: Codable, Hashable, Sendable {
    public var interfaces: [NetworkInterfaceMetrics]
    public var vnstat: VnstatSummary?

    public init(interfaces: [NetworkInterfaceMetrics], vnstat: VnstatSummary? = nil) {
        self.interfaces = interfaces
        self.vnstat = vnstat
    }

    public func filteredInterfaces(includeVirtual: Bool) -> [NetworkInterfaceMetrics] {
        if includeVirtual {
            return interfaces
        }
        let physical = interfaces.filter { !$0.isVirtual }
        return physical.isEmpty ? interfaces : physical
    }

    public func totalRxBytesPerSec(includeVirtual: Bool = false) -> Double {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 + $1.rxBytesPerSec }
    }

    public func totalTxBytesPerSec(includeVirtual: Bool = false) -> Double {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 + $1.txBytesPerSec }
    }

    public func totalBootRxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.bootRxBytes }
    }

    public func totalBootTxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.bootTxBytes }
    }

    public func totalSessionRxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.sessionRxBytes }
    }

    public func totalSessionTxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.sessionTxBytes }
    }

    public static let empty = NetworkMetrics(interfaces: [], vnstat: nil)
}

// MARK: - Disk & I/O Metrics

/// Filesystem capacity metrics for a mounted volume.
public struct DiskMountMetrics: Identifiable, Codable, Hashable, Sendable {
    public var id: String { mountPoint }
    public var device: String
    public var mountPoint: String
    public var filesystem: String
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var availableBytes: UInt64
    public var isSystemPseudo: Bool

    public init(
        device: String,
        mountPoint: String,
        filesystem: String,
        totalBytes: UInt64,
        usedBytes: UInt64,
        availableBytes: UInt64,
        isSystemPseudo: Bool = false
    ) {
        self.device = device
        self.mountPoint = mountPoint
        self.filesystem = filesystem
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.isSystemPseudo = isSystemPseudo
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }
}

/// Aggregated block-device read/write throughput derived from `/proc/diskstats`.
public struct DiskIOMetrics: Codable, Hashable, Sendable {
    public var readBytesPerSec: Double
    public var writeBytesPerSec: Double

    public init(readBytesPerSec: Double, writeBytesPerSec: Double) {
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }

    public static let empty = DiskIOMetrics(readBytesPerSec: 0, writeBytesPerSec: 0)
}

// MARK: - Process & Thread Metrics

/// System-wide process and scheduler thread counts.
public struct ProcessThreadSummary: Codable, Hashable, Sendable {
    public var totalProcesses: Int
    public var totalThreads: Int
    public var runningThreads: Int
    public var blockedThreads: Int

    public init(
        totalProcesses: Int,
        totalThreads: Int,
        runningThreads: Int,
        blockedThreads: Int
    ) {
        self.totalProcesses = totalProcesses
        self.totalThreads = totalThreads
        self.runningThreads = runningThreads
        self.blockedThreads = blockedThreads
    }

    public static let empty = ProcessThreadSummary(
        totalProcesses: 0,
        totalThreads: 0,
        runningThreads: 0,
        blockedThreads: 0
    )
}

/// Top process row with per-process thread count (`nlwp`).
public struct ProcessEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { pid }
    public var pid: Int
    public var command: String
    public var user: String
    public var threadCount: Int
    public var cpuPercent: Double
    public var memoryPercent: Double

    public init(
        pid: Int,
        command: String,
        user: String,
        threadCount: Int,
        cpuPercent: Double,
        memoryPercent: Double
    ) {
        self.pid = pid
        self.command = command
        self.user = user
        self.threadCount = threadCount
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
    }
}

// MARK: - Container Metrics (Docker / Podman)

/// Supported Linux container runtime detected on the remote host.
public enum ContainerRuntimeKind: String, Codable, Hashable, Sendable {
    case docker
    case podman

    public var displayName: String {
        switch self {
        case .docker: return "Docker"
        case .podman: return "Podman"
        }
    }
}

/// Availability and diagnostic state of remote container collection.
public enum ContainerStatusAvailability: String, Codable, Hashable, Sendable {
    case unavailable
    case ok
    case permissionDenied
    case daemonStopped
    case error
}

/// Normalized lifecycle state of a single container.
public enum ContainerState: String, Codable, Hashable, Sendable {
    case running
    case paused
    case restarting
    case exited
    case created
    case dead
    case unknown

    public init(rawState: String) {
        switch rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "up":
            self = .running
        case "paused":
            self = .paused
        case "restarting":
            self = .restarting
        case "exited", "stopped":
            self = .exited
        case "created", "configured":
            self = .created
        case "dead", "removing":
            self = .dead
        default:
            self = .unknown
        }
    }

    public var isRunning: Bool {
        self == .running
    }

    public var isAbnormal: Bool {
        self == .restarting || self == .dead
    }

    public var label: String {
        switch self {
        case .running: return "运行中"
        case .paused: return "已暂停"
        case .restarting: return "重启中"
        case .exited: return "已停止"
        case .created: return "已创建"
        case .dead: return "异常终止"
        case .unknown: return "未知"
        }
    }
}

/// Snapshot of a single Docker / Podman container and its latest sampled resource usage.
public struct ContainerEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var image: String
    public var state: ContainerState
    public var statusText: String
    public var ports: String
    public var cpuPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var memoryLimitBytes: UInt64?
    public var memoryPercent: Double?

    public init(
        id: String,
        name: String,
        image: String,
        state: ContainerState,
        statusText: String,
        ports: String = "",
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        memoryLimitBytes: UInt64? = nil,
        memoryPercent: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.statusText = statusText
        self.ports = ports
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.memoryPercent = memoryPercent
    }

    /// Extracts `(healthy)`, `(unhealthy)`, or `(starting)` health indicator from status text.
    public var healthBadge: String? {
        let lower = statusText.lowercased()
        if lower.contains("(unhealthy)") { return "unhealthy" }
        if lower.contains("(healthy)") { return "healthy" }
        if lower.contains("(health: starting)") || lower.contains("(starting)") { return "starting" }
        return nil
    }

    public var isUnhealthy: Bool {
        healthBadge == "unhealthy"
    }

    /// Compact deduplicated port summary (e.g. `0.0.0.0:80->80/tcp, [::]:80->80/tcp` -> `80→80/tcp`).
    public var compactPorts: String {
        let trimmed = ports.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "--" }

        var seen: Set<String> = []
        var items: [String] = []
        for rawPart in trimmed.split(separator: ",") {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }

            let formatted: String
            if let arrowRange = part.range(of: "->") {
                let hostSide = String(part[..<arrowRange.lowerBound])
                let containerSide = String(part[arrowRange.upperBound...])
                let hostPort: String
                if let lastColon = hostSide.lastIndex(of: ":") {
                    hostPort = String(hostSide[hostSide.index(after: lastColon)...])
                } else {
                    hostPort = hostSide
                }
                formatted = "\(hostPort)→\(containerSide)"
            } else {
                formatted = part
            }

            if seen.insert(formatted).inserted {
                items.append(formatted)
            }
        }
        return items.isEmpty ? "--" : items.joined(separator: ", ")
    }
}

/// Aggregated container runtime status and container rows for one server.
public struct ContainerSummary: Codable, Hashable, Sendable {
    public var runtime: ContainerRuntimeKind?
    public var availability: ContainerStatusAvailability
    public var errorDetail: String?
    public var containers: [ContainerEntry]

    public init(
        runtime: ContainerRuntimeKind? = nil,
        availability: ContainerStatusAvailability = .unavailable,
        errorDetail: String? = nil,
        containers: [ContainerEntry] = []
    ) {
        self.runtime = runtime
        self.availability = availability
        self.errorDetail = errorDetail
        self.containers = containers
    }

    public static let unavailable = ContainerSummary(
        runtime: nil,
        availability: .unavailable,
        errorDetail: nil,
        containers: []
    )

    public var hasRuntime: Bool {
        availability != .unavailable && runtime != nil
    }

    public var totalCount: Int {
        containers.count
    }

    public var runningCount: Int {
        containers.filter(\.state.isRunning).count
    }

    public var pausedCount: Int {
        containers.filter { $0.state == .paused }.count
    }

    public var abnormalCount: Int {
        containers.filter { $0.state.isAbnormal || $0.isUnhealthy }.count
    }

    public var stoppedCount: Int {
        containers.filter { !$0.state.isRunning && $0.state != .paused && !$0.state.isAbnormal }.count
    }
}

// MARK: - GPU Monitoring Models (iGPU & dGPU)

/// GPU hardware vendor classification.
public enum GPUVendor: String, Codable, Hashable, Sendable {
    case apple
    case intel
    case amd
    case nvidia
    case other

    public var displayName: String {
        switch self {
        case .apple: return "Apple"
        case .intel: return "Intel"
        case .amd: return "AMD"
        case .nvidia: return "NVIDIA"
        case .other: return "GPU"
        }
    }
}

/// Integrated GPU (核显) vs Discrete GPU (独显) classification.
public enum GPUKind: String, Codable, Hashable, Sendable {
    case integrated
    case discrete
    case unknown

    public var displayLabel: String {
        switch self {
        case .integrated: return "核显"
        case .discrete: return "独显"
        case .unknown: return "GPU"
        }
    }
}

/// Telemetry source used to collect live GPU utilization on the remote Linux host.
public enum GPUTelemetrySource: String, Codable, Hashable, Sendable {
    case intelGpuTop
    case drmFdinfo
    case intelRc6
    case amdSysfs
    case nvidiaSmi
    case iokit
    case freqOnly

    public var badgeLabel: String {
        switch self {
        case .intelGpuTop: return "PMU"
        case .drmFdinfo: return "DRM"
        case .intelRc6: return "RC6"
        case .amdSysfs: return "Sysfs"
        case .nvidiaSmi: return "NVML"
        case .iokit: return "IOKit"
        case .freqOnly: return "频率"
        }
    }
}

/// Per-engine GPU busy percentage (e.g., Intel Render/3D, Video QSV/VAAPI, Video Enhance, Copy, Compute).
public struct GPUEngineMetric: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var utilizationPercent: Double

    public init(id: String, name: String, utilizationPercent: Double) {
        self.id = id
        self.name = name
        self.utilizationPercent = utilizationPercent
    }
}

/// Real-time telemetry for a single detected GPU (integrated or discrete).
public struct GPUDeviceMetrics: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var cardName: String?
    public var name: String
    public var vendor: GPUVendor
    public var kind: GPUKind
    public var driver: String?
    public var sriovVFCount: Int?
    public var utilizationPercent: Double?
    public var engines: [GPUEngineMetric]
    public var memoryUsedBytes: UInt64?
    public var memoryTotalBytes: UInt64?
    public var memoryIsShared: Bool
    public var temperatureCelsius: Double?
    public var powerWatts: Double?
    public var clockMHz: Double?
    public var maxClockMHz: Double?
    public var telemetrySource: GPUTelemetrySource
    public var telemetryNote: String?

    public init(
        id: String,
        cardName: String? = nil,
        name: String,
        vendor: GPUVendor,
        kind: GPUKind,
        driver: String? = nil,
        sriovVFCount: Int? = nil,
        utilizationPercent: Double? = nil,
        engines: [GPUEngineMetric] = [],
        memoryUsedBytes: UInt64? = nil,
        memoryTotalBytes: UInt64? = nil,
        memoryIsShared: Bool = false,
        temperatureCelsius: Double? = nil,
        powerWatts: Double? = nil,
        clockMHz: Double? = nil,
        maxClockMHz: Double? = nil,
        telemetrySource: GPUTelemetrySource = .freqOnly,
        telemetryNote: String? = nil
    ) {
        self.id = id
        self.cardName = cardName
        self.name = name
        self.vendor = vendor
        self.kind = kind
        self.driver = driver
        self.sriovVFCount = sriovVFCount
        self.utilizationPercent = utilizationPercent
        self.engines = engines
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryIsShared = memoryIsShared
        self.temperatureCelsius = temperatureCelsius
        self.powerWatts = powerWatts
        self.clockMHz = clockMHz
        self.maxClockMHz = maxClockMHz
        self.telemetrySource = telemetrySource
        self.telemetryNote = telemetryNote
    }

    public var memoryUsedPercent: Double? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return nil }
        return min(100.0, max(0.0, (Double(used) / Double(total)) * 100.0))
    }
}

/// Host-level GPU monitoring summary (empty when the host has no real GPU).
public struct GPUSummary: Codable, Hashable, Sendable {
    public var devices: [GPUDeviceMetrics]

    public init(devices: [GPUDeviceMetrics] = []) {
        self.devices = devices
    }

    public static let empty = GPUSummary(devices: [])

    public var hasGPU: Bool {
        !devices.isEmpty
    }

    public var maxUtilizationPercent: Double? {
        devices.compactMap(\.utilizationPercent).max()
    }
}

// MARK: - Thermal / Temperature Monitoring Models

/// Semantic category of a hardware thermal sensor.
public enum ThermalSensorCategory: String, Codable, Hashable, Sendable {
    case cpu
    case gpu
    case disk
    case motherboard
    case battery
    case other

    public var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .disk: return "硬盘"
        case .motherboard: return "主板 / 系统"
        case .battery: return "电池"
        case .other: return "传感器"
        }
    }

    public var sortPriority: Int {
        switch self {
        case .cpu: return 0
        case .gpu: return 1
        case .motherboard: return 2
        case .disk: return 3
        case .battery: return 4
        case .other: return 5
        }
    }
}

/// Single curated hardware temperature sensor reading in degrees Celsius.
public struct ThermalSensorReading: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var category: ThermalSensorCategory
    public var celsius: Double
    public var criticalCelsius: Double?

    public init(
        id: String,
        name: String,
        category: ThermalSensorCategory,
        celsius: Double,
        criticalCelsius: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.celsius = celsius
        self.criticalCelsius = criticalCelsius
    }
}

/// Host-level hardware temperature summary (empty when the host exposes no thermal sensors, e.g. cloud VMs).
public struct ThermalMetrics: Codable, Hashable, Sendable {
    public var cpuCelsius: Double?
    public var gpuCelsius: Double?
    public var systemCelsius: Double?
    public var sensors: [ThermalSensorReading]

    public init(
        cpuCelsius: Double? = nil,
        gpuCelsius: Double? = nil,
        systemCelsius: Double? = nil,
        sensors: [ThermalSensorReading] = []
    ) {
        self.cpuCelsius = cpuCelsius
        self.gpuCelsius = gpuCelsius
        self.systemCelsius = systemCelsius
        self.sensors = sensors
    }

    public static let empty = ThermalMetrics()

    /// Whether at least one valid hardware temperature reading is available.
    public var hasTemperature: Bool {
        primaryCelsius != nil || !sensors.isEmpty
    }

    /// Headline temperature for compact displays (prefers CPU > System > GPU > hottest sensor).
    public var primaryCelsius: Double? {
        cpuCelsius ?? systemCelsius ?? gpuCelsius ?? sensors.map(\.celsius).max()
    }

    /// Concise label matching `primaryCelsius`.
    public var primaryLabel: String {
        if cpuCelsius != nil { return "CPU" }
        if systemCelsius != nil { return "系统" }
        if gpuCelsius != nil { return "GPU" }
        return sensors.max(by: { $0.celsius < $1.celsius })?.name ?? "温度"
    }

    /// Highest temperature across all available readings.
    public var maxCelsius: Double? {
        let candidates = [cpuCelsius, gpuCelsius, systemCelsius].compactMap { $0 } + sensors.map(\.celsius)
        return candidates.max()
    }
}

// MARK: - Metric Snapshot & Compact Time-Series Point

/// Complete point-in-time metric snapshot for one server.
public struct MetricSnapshot: Codable, Hashable, Sendable {
    public var timestamp: Date
    public var uptimeSeconds: Double
    public var latencyMs: Double?
    public var cpu: CpuMetrics
    public var memory: MemoryMetrics
    public var network: NetworkMetrics
    public var diskMounts: [DiskMountMetrics]
    public var diskIO: DiskIOMetrics
    public var processSummary: ProcessThreadSummary
    public var topProcesses: [ProcessEntry]
    public var containers: ContainerSummary
    public var gpus: GPUSummary
    public var thermal: ThermalMetrics

    public init(
        timestamp: Date = Date(),
        uptimeSeconds: Double,
        latencyMs: Double? = nil,
        cpu: CpuMetrics,
        memory: MemoryMetrics,
        network: NetworkMetrics,
        diskMounts: [DiskMountMetrics],
        diskIO: DiskIOMetrics,
        processSummary: ProcessThreadSummary,
        topProcesses: [ProcessEntry],
        containers: ContainerSummary = .unavailable,
        gpus: GPUSummary = .empty,
        thermal: ThermalMetrics = .empty
    ) {
        self.timestamp = timestamp
        self.uptimeSeconds = uptimeSeconds
        self.latencyMs = latencyMs
        self.cpu = cpu
        self.memory = memory
        self.network = network
        self.diskMounts = diskMounts
        self.diskIO = diskIO
        self.processSummary = processSummary
        self.topProcesses = topProcesses
        self.containers = containers
        self.gpus = gpus
        self.thermal = thermal
    }

    public func filteredDiskMounts(showAll: Bool) -> [DiskMountMetrics] {
        if showAll {
            return diskMounts
        }
        return diskMounts.filter { !$0.isSystemPseudo }
    }

    public func toTimeSeriesPoint(includeVirtualNetwork: Bool = false) -> TimeSeriesPoint {
        TimeSeriesPoint(
            timestamp: timestamp,
            cpuTotal: cpu.totalPercent,
            cpuUser: cpu.userPercent,
            cpuSystem: cpu.systemPercent,
            cpuIowait: cpu.iowaitPercent,
            load1: cpu.load1,
            memUsedPercent: memory.usedPercent,
            memCachedPercent: memory.cachedPercent,
            swapUsedPercent: memory.swapUsedPercent,
            netRxBytesPerSec: network.totalRxBytesPerSec(includeVirtual: includeVirtualNetwork),
            netTxBytesPerSec: network.totalTxBytesPerSec(includeVirtual: includeVirtualNetwork),
            diskReadBytesPerSec: diskIO.readBytesPerSec,
            diskWriteBytesPerSec: diskIO.writeBytesPerSec,
            gpuUtilPercent: gpus.maxUtilizationPercent,
            cpuTempCelsius: thermal.primaryCelsius
        )
    }
}

/// Compact scalar-only sample stored in the 15-minute in-memory `RingBuffer` (~128 bytes).
public struct TimeSeriesPoint: Identifiable, Codable, Hashable, Sendable {
    public var id: Date { timestamp }
    public let timestamp: Date
    public let cpuTotal: Double
    public let cpuUser: Double
    public let cpuSystem: Double
    public let cpuIowait: Double
    public let load1: Double
    public let memUsedPercent: Double
    public let memCachedPercent: Double
    public let swapUsedPercent: Double
    public let netRxBytesPerSec: Double
    public let netTxBytesPerSec: Double
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let gpuUtilPercent: Double?
    public let cpuTempCelsius: Double?

    public init(
        timestamp: Date,
        cpuTotal: Double,
        cpuUser: Double,
        cpuSystem: Double,
        cpuIowait: Double,
        load1: Double,
        memUsedPercent: Double,
        memCachedPercent: Double,
        swapUsedPercent: Double,
        netRxBytesPerSec: Double,
        netTxBytesPerSec: Double,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        gpuUtilPercent: Double? = nil,
        cpuTempCelsius: Double? = nil
    ) {
        self.timestamp = timestamp
        self.cpuTotal = cpuTotal
        self.cpuUser = cpuUser
        self.cpuSystem = cpuSystem
        self.cpuIowait = cpuIowait
        self.load1 = load1
        self.memUsedPercent = memUsedPercent
        self.memCachedPercent = memCachedPercent
        self.swapUsedPercent = swapUsedPercent
        self.netRxBytesPerSec = netRxBytesPerSec
        self.netTxBytesPerSec = netTxBytesPerSec
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.gpuUtilPercent = gpuUtilPercent
        self.cpuTempCelsius = cpuTempCelsius
    }
}

// MARK: - Connection Lifecycle & Host Key Verification

/// Challenge surfaced to the user when connecting to a host absent from `~/.ssh/known_hosts`.
public struct HostKeyChallenge: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let serverId: UUID
    public let host: String
    public let port: Int
    public let keyType: String
    public let fingerprintSHA256: String
    public let publicKeyLine: String

    public init(
        id: UUID = UUID(),
        serverId: UUID,
        host: String,
        port: Int,
        keyType: String,
        fingerprintSHA256: String,
        publicKeyLine: String
    ) {
        self.id = id
        self.serverId = serverId
        self.host = host
        self.port = port
        self.keyType = keyType
        self.fingerprintSHA256 = fingerprintSHA256
        self.publicKeyLine = publicKeyLine
    }
}

/// Live connection state of a single server's SSH monitoring session.
public enum ServerConnectionState: Equatable, Hashable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int, nextRetrySeconds: Int, lastError: String)
    case awaitingHostKey(HostKeyChallenge)
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isConnectingOrReconnecting: Bool {
        switch self {
        case .connecting, .reconnecting:
            return true
        default:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .disconnected:
            return "未连接"
        case .connecting:
            return "连接中…"
        case .connected:
            return "在线"
        case .reconnecting(let attempt, let nextRetrySeconds, _):
            return "重连中（第 \(attempt) 次，\(nextRetrySeconds)s）"
        case .awaitingHostKey:
            return "待验证主机密钥"
        case .failed:
            return "连接失败"
        }
    }

    public var errorDetail: String? {
        switch self {
        case .reconnecting(_, _, let lastError):
            return lastError
        case .failed(let message):
            return message
        default:
            return nil
        }
    }
}

// MARK: - Observable Per-Server Runtime State

/// Main-actor observable state container for a single monitored server.
@Observable
@MainActor
public final class ServerRuntimeState: Identifiable {
    @ObservationIgnored public nonisolated let id: UUID
    public var config: ServerConfig
    public var connectionState: ServerConnectionState
    public var staticInfo: StaticSystemInfo?
    public var latestSnapshot: MetricSnapshot?
    public var history: RingBuffer<TimeSeriesPoint>
    public var lastUpdated: Date?
    public var isVisibleInDetail: Bool
    /// Dedicated container snapshot updated ONLY when container state/stats actually change (~6–10s).
    /// Reading `latestContainers` (instead of `latestSnapshot?.containers`) completely isolates
    /// the Containers tab & detail views from 1s/2s CPU/network metric ticks!
    public var latestContainers: ContainerSummary = .unavailable
    /// Monotonically incremented ONLY when `latestContainers` actually changes.
    public var containersRevision: UInt64 = 0

    public init(
        config: ServerConfig,
        connectionState: ServerConnectionState = .disconnected,
        staticInfo: StaticSystemInfo? = nil,
        latestSnapshot: MetricSnapshot? = nil,
        history: RingBuffer<TimeSeriesPoint> = RingBuffer(capacity: RingBuffer<TimeSeriesPoint>.defaultCapacity),
        lastUpdated: Date? = nil,
        isVisibleInDetail: Bool = false
    ) {
        self.id = config.id
        self.config = config
        self.connectionState = connectionState
        self.staticInfo = staticInfo
        self.latestSnapshot = latestSnapshot
        self.history = history
        self.lastUpdated = lastUpdated
        self.isVisibleInDetail = isVisibleInDetail
        if let initialContainers = latestSnapshot?.containers {
            self.latestContainers = initialContainers
            if initialContainers.hasRuntime {
                self.containersRevision = 1
            }
        }
    }

    public func applySnapshot(_ snapshot: MetricSnapshot, point: TimeSeriesPoint? = nil) {
        let containersChanged = (latestContainers != snapshot.containers)
        latestSnapshot = snapshot
        lastUpdated = snapshot.timestamp
        history.append(point ?? snapshot.toTimeSeriesPoint())
        if containersChanged {
            latestContainers = snapshot.containers
            containersRevision &+= 1
        }
    }

    /// Patches a single container row immediately after a lifecycle action (start/stop/restart)
    /// without waiting for the periodic 6s container collector tick.
    public func updateSingleContainer(_ updated: ContainerEntry, runtime: ContainerRuntimeKind? = nil) {
        var summary = latestContainers
        if summary.runtime == nil, let runtime {
            summary.runtime = runtime
        }
        if summary.availability != .ok {
            summary.availability = .ok
        }
        if let idx = summary.containers.firstIndex(where: { $0.id == updated.id || $0.name == updated.name }) {
            var merged = updated
            if merged.state.isRunning {
                if summary.containers[idx].state.isRunning {
                    merged.cpuPercent = merged.cpuPercent ?? summary.containers[idx].cpuPercent
                    merged.memoryUsedBytes = merged.memoryUsedBytes ?? summary.containers[idx].memoryUsedBytes
                    merged.memoryLimitBytes = merged.memoryLimitBytes ?? summary.containers[idx].memoryLimitBytes
                    merged.memoryPercent = merged.memoryPercent ?? summary.containers[idx].memoryPercent
                }
            } else {
                merged.cpuPercent = nil
                merged.memoryUsedBytes = nil
                merged.memoryLimitBytes = nil
                merged.memoryPercent = nil
            }
            summary.containers[idx] = merged
        } else {
            summary.containers.append(updated)
        }
        guard summary != latestContainers else { return }
        latestContainers = summary
        if var snapshot = latestSnapshot {
            snapshot.containers = summary
            latestSnapshot = snapshot
        }
        containersRevision &+= 1
    }

    public func resetRuntimeData(clearHistory: Bool = false) {
        let hadContainers = latestContainers != .unavailable
        staticInfo = nil
        latestSnapshot = nil
        lastUpdated = nil
        if hadContainers {
            latestContainers = .unavailable
            containersRevision &+= 1
        }
        if clearHistory {
            history.removeAll(keepingCapacity: true)
        }
    }
}

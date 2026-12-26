import Foundation
import Observation

// MARK: - Static System Information

/// Static host metadata collected once when an SSH monitoring session connects.
struct StaticSystemInfo: Codable, Hashable, Sendable {
    var hostname: String
    var osName: String
    var osVersion: String
    var kernelVersion: String
    var architecture: String
    var cpuModel: String
    var physicalCores: Int
    var logicalCores: Int
    var sshTargetHost: String
    var interfaceIPs: [String]
    var hasVnstat: Bool
    var containerRuntime: ContainerRuntimeKind?

    init(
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

    var osDisplayString: String {
        let trimmedVersion = osVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVersion.isEmpty || osName.contains(trimmedVersion) {
            return osName
        }
        return "\(osName) \(trimmedVersion)"
    }

    var coreSummary: String {
        if physicalCores > 0 && physicalCores != logicalCores {
            return "\(physicalCores) 核 / \(logicalCores) 线程"
        }
        return "\(max(logicalCores, physicalCores)) 核"
    }
}

// MARK: - CPU Metrics

/// Per-logical-CPU utilization sample.
struct CoreUsage: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    var usagePercent: Double

    init(id: Int, usagePercent: Double) {
        self.id = id
        self.usagePercent = usagePercent
    }
}

/// CPU utilization breakdown, load averages, and per-core utilization.
struct CpuMetrics: Codable, Hashable, Sendable {
    var totalPercent: Double
    var userPercent: Double
    var systemPercent: Double
    var iowaitPercent: Double
    var idlePercent: Double
    var load1: Double
    var load5: Double
    var load15: Double
    var perCoreUsage: [CoreUsage]

    init(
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

    static let empty = CpuMetrics(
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
struct MemoryMetrics: Codable, Hashable, Sendable {
    var totalBytes: UInt64
    var usedBytes: UInt64
    var availableBytes: UInt64
    var cachedBytes: UInt64
    var buffersBytes: UInt64
    var swapTotalBytes: UInt64
    var swapUsedBytes: UInt64

    init(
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

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }

    var availablePercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(availableBytes) / Double(totalBytes)) * 100))
    }

    var cachedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(cachedBytes) / Double(totalBytes)) * 100))
    }

    var buffersPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(buffersBytes) / Double(totalBytes)) * 100))
    }

    var swapUsedPercent: Double {
        guard swapTotalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(swapUsedBytes) / Double(swapTotalBytes)) * 100))
    }

    var hasSwap: Bool {
        swapTotalBytes > 0
    }

    static let empty = MemoryMetrics(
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
struct NetworkInterfaceMetrics: Identifiable, Codable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var isVirtual: Bool
    var rxBytesPerSec: Double
    var txBytesPerSec: Double
    var bootRxBytes: UInt64
    var bootTxBytes: UInt64
    var sessionRxBytes: UInt64
    var sessionTxBytes: UInt64

    init(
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
struct VnstatSummary: Codable, Hashable, Sendable {
    var todayRxBytes: UInt64
    var todayTxBytes: UInt64
    var monthRxBytes: UInt64
    var monthTxBytes: UInt64
    var interfaceName: String?

    init(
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

    var todayTotalBytes: UInt64 {
        todayRxBytes &+ todayTxBytes
    }

    var monthTotalBytes: UInt64 {
        monthRxBytes &+ monthTxBytes
    }
}

/// Aggregated network interface metrics plus optional vnstat daily/monthly totals.
struct NetworkMetrics: Codable, Hashable, Sendable {
    var interfaces: [NetworkInterfaceMetrics]
    var vnstat: VnstatSummary?

    init(interfaces: [NetworkInterfaceMetrics], vnstat: VnstatSummary? = nil) {
        self.interfaces = interfaces
        self.vnstat = vnstat
    }

    func filteredInterfaces(includeVirtual: Bool) -> [NetworkInterfaceMetrics] {
        if includeVirtual {
            return interfaces
        }
        let physical = interfaces.filter { !$0.isVirtual }
        return physical.isEmpty ? interfaces : physical
    }

    func totalRxBytesPerSec(includeVirtual: Bool = false) -> Double {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 + $1.rxBytesPerSec }
    }

    func totalTxBytesPerSec(includeVirtual: Bool = false) -> Double {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 + $1.txBytesPerSec }
    }

    func totalBootRxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.bootRxBytes }
    }

    func totalBootTxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.bootTxBytes }
    }

    func totalSessionRxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.sessionRxBytes }
    }

    func totalSessionTxBytes(includeVirtual: Bool = false) -> UInt64 {
        filteredInterfaces(includeVirtual: includeVirtual)
            .reduce(0) { $0 &+ $1.sessionTxBytes }
    }

    static let empty = NetworkMetrics(interfaces: [], vnstat: nil)
}

// MARK: - Disk & I/O Metrics

/// Filesystem capacity metrics for a mounted volume.
struct DiskMountMetrics: Identifiable, Codable, Hashable, Sendable {
    var id: String { mountPoint }
    var device: String
    var mountPoint: String
    var filesystem: String
    var totalBytes: UInt64
    var usedBytes: UInt64
    var availableBytes: UInt64
    var isSystemPseudo: Bool

    init(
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

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }
}

/// Aggregated block-device read/write throughput derived from `/proc/diskstats`.
struct DiskIOMetrics: Codable, Hashable, Sendable {
    var readBytesPerSec: Double
    var writeBytesPerSec: Double

    init(readBytesPerSec: Double, writeBytesPerSec: Double) {
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }

    static let empty = DiskIOMetrics(readBytesPerSec: 0, writeBytesPerSec: 0)
}

// MARK: - Process & Thread Metrics

/// System-wide process and scheduler thread counts.
struct ProcessThreadSummary: Codable, Hashable, Sendable {
    var totalProcesses: Int
    var totalThreads: Int
    var runningThreads: Int
    var blockedThreads: Int

    init(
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

    static let empty = ProcessThreadSummary(
        totalProcesses: 0,
        totalThreads: 0,
        runningThreads: 0,
        blockedThreads: 0
    )
}

/// Top process row with per-process thread count (`nlwp`).
struct ProcessEntry: Identifiable, Codable, Hashable, Sendable {
    var id: Int { pid }
    var pid: Int
    var command: String
    var user: String
    var threadCount: Int
    var cpuPercent: Double
    var memoryPercent: Double

    init(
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
enum ContainerRuntimeKind: String, Codable, Hashable, Sendable {
    case docker
    case podman

    var displayName: String {
        switch self {
        case .docker: return "Docker"
        case .podman: return "Podman"
        }
    }
}

/// Availability and diagnostic state of remote container collection.
enum ContainerStatusAvailability: String, Codable, Hashable, Sendable {
    case unavailable
    case ok
    case permissionDenied
    case daemonStopped
    case error
}

/// Normalized lifecycle state of a single container.
enum ContainerState: String, Codable, Hashable, Sendable {
    case running
    case paused
    case restarting
    case exited
    case created
    case dead
    case unknown

    init(rawState: String) {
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

    var isRunning: Bool {
        self == .running
    }

    var isAbnormal: Bool {
        self == .restarting || self == .dead
    }

    var label: String {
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
struct ContainerEntry: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var image: String
    var state: ContainerState
    var statusText: String
    var ports: String
    var cpuPercent: Double?
    var memoryUsedBytes: UInt64?
    var memoryLimitBytes: UInt64?
    var memoryPercent: Double?

    init(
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
    var healthBadge: String? {
        let lower = statusText.lowercased()
        if lower.contains("(unhealthy)") { return "unhealthy" }
        if lower.contains("(healthy)") { return "healthy" }
        if lower.contains("(health: starting)") || lower.contains("(starting)") { return "starting" }
        return nil
    }

    var isUnhealthy: Bool {
        healthBadge == "unhealthy"
    }

    /// Compact deduplicated port summary (e.g. `0.0.0.0:80->80/tcp, [::]:80->80/tcp` -> `80→80/tcp`).
    var compactPorts: String {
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
struct ContainerSummary: Codable, Hashable, Sendable {
    var runtime: ContainerRuntimeKind?
    var availability: ContainerStatusAvailability
    var errorDetail: String?
    var containers: [ContainerEntry]

    init(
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

    static let unavailable = ContainerSummary(
        runtime: nil,
        availability: .unavailable,
        errorDetail: nil,
        containers: []
    )

    var hasRuntime: Bool {
        availability != .unavailable && runtime != nil
    }

    var totalCount: Int {
        containers.count
    }

    var runningCount: Int {
        containers.filter(\.state.isRunning).count
    }

    var pausedCount: Int {
        containers.filter { $0.state == .paused }.count
    }

    var abnormalCount: Int {
        containers.filter { $0.state.isAbnormal || $0.isUnhealthy }.count
    }

    var stoppedCount: Int {
        containers.filter { !$0.state.isRunning && $0.state != .paused && !$0.state.isAbnormal }.count
    }
}

// MARK: - GPU Monitoring Models (iGPU & dGPU)

/// GPU hardware vendor classification.
enum GPUVendor: String, Codable, Hashable, Sendable {
    case intel
    case amd
    case nvidia
    case other

    var displayName: String {
        switch self {
        case .intel: return "Intel"
        case .amd: return "AMD"
        case .nvidia: return "NVIDIA"
        case .other: return "GPU"
        }
    }
}

/// Integrated GPU (核显) vs Discrete GPU (独显) classification.
enum GPUKind: String, Codable, Hashable, Sendable {
    case integrated
    case discrete
    case unknown

    var displayLabel: String {
        switch self {
        case .integrated: return "核显"
        case .discrete: return "独显"
        case .unknown: return "GPU"
        }
    }
}

/// Telemetry source used to collect live GPU utilization on the remote Linux host.
enum GPUTelemetrySource: String, Codable, Hashable, Sendable {
    case intelGpuTop
    case drmFdinfo
    case intelRc6
    case amdSysfs
    case nvidiaSmi
    case freqOnly

    var badgeLabel: String {
        switch self {
        case .intelGpuTop: return "PMU"
        case .drmFdinfo: return "DRM"
        case .intelRc6: return "RC6"
        case .amdSysfs: return "Sysfs"
        case .nvidiaSmi: return "NVML"
        case .freqOnly: return "频率"
        }
    }
}

/// Per-engine GPU busy percentage (e.g., Intel Render/3D, Video QSV/VAAPI, Video Enhance, Copy, Compute).
struct GPUEngineMetric: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var utilizationPercent: Double

    init(id: String, name: String, utilizationPercent: Double) {
        self.id = id
        self.name = name
        self.utilizationPercent = utilizationPercent
    }
}

/// Real-time telemetry for a single detected GPU (integrated or discrete).
struct GPUDeviceMetrics: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var cardName: String?
    var name: String
    var vendor: GPUVendor
    var kind: GPUKind
    var driver: String?
    var sriovVFCount: Int?
    var utilizationPercent: Double?
    var engines: [GPUEngineMetric]
    var memoryUsedBytes: UInt64?
    var memoryTotalBytes: UInt64?
    var memoryIsShared: Bool
    var temperatureCelsius: Double?
    var powerWatts: Double?
    var clockMHz: Double?
    var maxClockMHz: Double?
    var telemetrySource: GPUTelemetrySource
    var telemetryNote: String?

    init(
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

    var memoryUsedPercent: Double? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return nil }
        return min(100.0, max(0.0, (Double(used) / Double(total)) * 100.0))
    }
}

/// Host-level GPU monitoring summary (empty when the host has no real GPU).
struct GPUSummary: Codable, Hashable, Sendable {
    var devices: [GPUDeviceMetrics]

    init(devices: [GPUDeviceMetrics] = []) {
        self.devices = devices
    }

    static let empty = GPUSummary(devices: [])

    var hasGPU: Bool {
        !devices.isEmpty
    }

    var maxUtilizationPercent: Double? {
        devices.compactMap(\.utilizationPercent).max()
    }
}

// MARK: - Metric Snapshot & Compact Time-Series Point

/// Complete point-in-time metric snapshot for one server.
struct MetricSnapshot: Codable, Hashable, Sendable {
    var timestamp: Date
    var uptimeSeconds: Double
    var latencyMs: Double?
    var cpu: CpuMetrics
    var memory: MemoryMetrics
    var network: NetworkMetrics
    var diskMounts: [DiskMountMetrics]
    var diskIO: DiskIOMetrics
    var processSummary: ProcessThreadSummary
    var topProcesses: [ProcessEntry]
    var containers: ContainerSummary
    var gpus: GPUSummary

    init(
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
        gpus: GPUSummary = .empty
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
    }

    func filteredDiskMounts(showAll: Bool) -> [DiskMountMetrics] {
        if showAll {
            return diskMounts
        }
        return diskMounts.filter { !$0.isSystemPseudo }
    }

    func toTimeSeriesPoint(includeVirtualNetwork: Bool = false) -> TimeSeriesPoint {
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
            gpuUtilPercent: gpus.maxUtilizationPercent
        )
    }
}

/// Compact scalar-only sample stored in the 15-minute in-memory `RingBuffer` (~120 bytes).
struct TimeSeriesPoint: Identifiable, Codable, Hashable, Sendable {
    var id: Date { timestamp }
    let timestamp: Date
    let cpuTotal: Double
    let cpuUser: Double
    let cpuSystem: Double
    let cpuIowait: Double
    let load1: Double
    let memUsedPercent: Double
    let memCachedPercent: Double
    let swapUsedPercent: Double
    let netRxBytesPerSec: Double
    let netTxBytesPerSec: Double
    let diskReadBytesPerSec: Double
    let diskWriteBytesPerSec: Double
    let gpuUtilPercent: Double?

    init(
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
        gpuUtilPercent: Double? = nil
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
    }
}

// MARK: - Connection Lifecycle & Host Key Verification

/// Challenge surfaced to the user when connecting to a host absent from `~/.ssh/known_hosts`.
struct HostKeyChallenge: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let serverId: UUID
    let host: String
    let port: Int
    let keyType: String
    let fingerprintSHA256: String
    let publicKeyLine: String

    init(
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
enum ServerConnectionState: Equatable, Hashable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int, nextRetrySeconds: Int, lastError: String)
    case awaitingHostKey(HostKeyChallenge)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isConnectingOrReconnecting: Bool {
        switch self {
        case .connecting, .reconnecting:
            return true
        default:
            return false
        }
    }

    var statusLabel: String {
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

    var errorDetail: String? {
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

// MARK: - V2 Extensibility Placeholder (e.g. GPU Module)

/// Extensible metric slot kind reserved for post-V1 modules such as NVIDIA/AMD GPU monitoring.
enum MetricExtensionKind: String, Codable, Hashable, Sendable {
    /// Reserved for V2 GPU collector module (not collected in V1).
    case gpu
}

/// Protocol for optional future metric extension modules (V2+).
protocol MetricExtensionProvider: Sendable {
    var kind: MetricExtensionKind { get }
    var displayTitle: String { get }
}

/// Lightweight placeholder slot carried by `ServerRuntimeState` for future V2 modules.
struct MetricExtensionSlot: Identifiable, Hashable, Sendable {
    let id: String
    let kind: MetricExtensionKind
    let displayTitle: String
    let isAvailable: Bool

    init(
        id: String,
        kind: MetricExtensionKind,
        displayTitle: String,
        isAvailable: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayTitle = displayTitle
        self.isAvailable = isAvailable
    }
}

// MARK: - Observable Per-Server Runtime State

/// Main-actor observable state container for a single monitored server.
@Observable
@MainActor
final class ServerRuntimeState: Identifiable {
    @ObservationIgnored nonisolated let id: UUID
    var config: ServerConfig
    var connectionState: ServerConnectionState
    var staticInfo: StaticSystemInfo?
    var latestSnapshot: MetricSnapshot?
    var history: RingBuffer<TimeSeriesPoint>
    var lastUpdated: Date?
    var isVisibleInDetail: Bool
    var extensionSlots: [MetricExtensionSlot]

    init(
        config: ServerConfig,
        connectionState: ServerConnectionState = .disconnected,
        staticInfo: StaticSystemInfo? = nil,
        latestSnapshot: MetricSnapshot? = nil,
        history: RingBuffer<TimeSeriesPoint> = RingBuffer(capacity: RingBuffer<TimeSeriesPoint>.defaultCapacity),
        lastUpdated: Date? = nil,
        isVisibleInDetail: Bool = false,
        extensionSlots: [MetricExtensionSlot] = []
    ) {
        self.id = config.id
        self.config = config
        self.connectionState = connectionState
        self.staticInfo = staticInfo
        self.latestSnapshot = latestSnapshot
        self.history = history
        self.lastUpdated = lastUpdated
        self.isVisibleInDetail = isVisibleInDetail
        self.extensionSlots = extensionSlots
    }

    func applySnapshot(_ snapshot: MetricSnapshot, point: TimeSeriesPoint? = nil) {
        latestSnapshot = snapshot
        lastUpdated = snapshot.timestamp
        history.append(point ?? snapshot.toTimeSeriesPoint())
    }

    func resetRuntimeData(clearHistory: Bool = false) {
        staticInfo = nil
        latestSnapshot = nil
        lastUpdated = nil
        if clearHistory {
            history.removeAll(keepingCapacity: true)
        }
    }
}

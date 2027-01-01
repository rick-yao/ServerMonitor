import Foundation
import Darwin

/// Errors thrown when a collector frame cannot be parsed at all.
public enum MetricsParserError: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case missingSections

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "采集帧内容为空"
        case .missingSections:
            return "采集帧中未包含有效的系统指标分段"
        }
    }
}

/// Convenience alias reflecting that the parser handles both remote Linux (`/proc`) and remote macOS (`Darwin`) frames.
public typealias RemoteMetricsParser = LinuxMetricsParser

/// High-throughput single-pass UTF-8 parser for remote Linux (`/proc`) and macOS (`Darwin`) telemetry frames.
///
/// Implemented as an `actor` to guarantee Swift 6 strict-concurrency safety while maintaining
/// previous-frame CPU jiffies, NIC counters, session traffic accumulators, disk sector counters,
/// cached disk mounts, and cached `vnstat` summaries across consecutive frames.
///
/// Hot-path optimizations:
/// - Zero Obj-C `NSString` / `CharacterSet` bridging (`trimmingCharacters`, `replacingOccurrences`)
/// - Single-pass `memchr` line scanning directly over contiguous UTF-8 bytes
/// - Inline ASCII integer / floating-point parsers (zero intermediate `[Substring]`/`String` arrays)
/// - Flat indexed per-core CPU storage (zero Dictionary hashing or `keys.sorted()` per frame)
/// - Stack-local `MemInfo` accumulators (zero `[String: UInt64]` Dictionary per frame)
public actor LinuxMetricsParser: MetricsFrameParsing {
    // MARK: - Internal Counter Types

    private struct CpuJiffies: Sendable {
        let user: UInt64
        let nice: UInt64
        let system: UInt64
        let idle: UInt64
        let iowait: UInt64
        let irq: UInt64
        let softirq: UInt64
        let steal: UInt64
    }

    private struct DirectCpuPercent: Sendable {
        let user: Double
        let system: Double
        let idle: Double
    }

    private struct ByteCounterPair: Sendable {
        let rx: UInt64
        let tx: UInt64
    }

    private struct SectorCounterPair: Sendable {
        let readSectors: UInt64
        let writeSectors: UInt64
    }

    private struct DiskStatRow: Sendable {
        let name: String
        let readSectors: UInt64
        let writeSectors: UInt64
    }

    private struct ContainerResourceSample: Sendable {
        let cpuPercent: Double?
        let memoryUsedBytes: UInt64?
        let memoryLimitBytes: UInt64?
        let memoryPercent: Double?
    }

    private struct DrmFdinfoSample: Sendable {
        let renderNs: UInt64
        let videoNs: UInt64
        let vecsNs: UInt64
        let copyNs: UInt64
        let computeNs: UInt64
    }

    private struct RawGpuDev: Sendable {
        let slot: String
        let cardName: String
        let vendorHex: String
        let deviceHex: String
        let driver: String
        let sriovVFCount: Int
        let rawName: String
    }

    private struct RawIntelSysfs: Sendable {
        let actFreqMHz: Double?
        let curFreqMHz: Double?
        let maxFreqMHz: Double?
        let rc6ResidencyMs: UInt64?
        let tempMilliC: Double?
        let powerMicroW: Double?
    }

    private struct RawAmdSysfs: Sendable {
        let busyPercent: Double?
        let vramUsed: UInt64?
        let vramTotal: UInt64?
        let gttUsed: UInt64?
        let gttTotal: UInt64?
        let tempMilliC: Double?
        let powerMicroW: Double?
        let sclkMHz: Double?
    }

    private struct RawFdinfoRow: Sendable {
        let slot: String
        let clientID: String
        let renderNs: UInt64
        let videoNs: UInt64
        let vecsNs: UInt64
        let copyNs: UInt64
        let computeNs: UInt64
        let residentBytes: UInt64
    }

    private struct RawNvidiaRow: Sendable {
        let index: String
        let busID: String
        let name: String
        let gpuUtilPercent: Double?
        let memUsedMiB: Double?
        let memTotalMiB: Double?
        let tempC: Double?
        let powerW: Double?
        let clockMHz: Double?
        let maxClockMHz: Double?
    }

    private struct RawDarwinGpuRow: Sendable {
        let index: Int
        let model: String
        let deviceUtilPercent: Double?
        let rendererUtilPercent: Double?
        let tilerUtilPercent: Double?
        let inUseSysMemBytes: UInt64?
        let allocSysMemBytes: UInt64?
        let vramUsedBytes: UInt64?
        let vramFreeBytes: UInt64?
        let coreClockMHz: Double?
    }

    private struct RawThermalRow: Sendable {
        enum Source: Sendable {
            case hwmon
            case thermalZone
            case darwinTool
            case darwinBattery
        }
        let source: Source
        let driver: String
        let label: String
        let celsius: Double
        let criticalCelsius: Double?
    }

    private enum FrameSection {
        case none
        case timestamp
        case uptime
        case loadAvg
        case stat
        case memInfo
        case netDev
        case diskStats
        case df
        case procs
        case vnstat
        case containers
        case containerStats
        case gpu
        case thermal
    }

    // MARK: - Stateful Delta Storage

    private var previousRemoteTimestampMs: Int64?
    private var previousUptimeSeconds: Double?
    private var previousLocalTimestamp: Date?

    private var previousAggregateCpu: CpuJiffies?
    private var previousPerCoreFlat: ContiguousArray<CpuJiffies?> = []
    private var previousPerCoreOverflow: [Int: CpuJiffies] = [:]

    private var previousNetCounters: [String: ByteCounterPair] = [:]
    private var sessionNetTotals: [String: ByteCounterPair] = [:]

    private var previousDiskSectors: [String: SectorCounterPair] = [:]
    private var cachedDiskMounts: [DiskMountMetrics] = []
    private var cachedVnstat: VnstatSummary?
    private var cachedContainers: ContainerSummary = .unavailable
    private var cachedContainerStats: [String: ContainerResourceSample] = [:]
    private var previousGpuTimeMs: Int64?
    private var previousIntelRc6Ms: [String: UInt64] = [:]
    private var previousDrmFdinfo: [String: DrmFdinfoSample] = [:]

    // Reusable scratch buffers to eliminate per-frame allocations
    private var scratchPerCoreFlat: ContiguousArray<CpuJiffies?> = []
    private var scratchDiskRows: [DiskStatRow] = []
    private var scratchVnstatBytes: [UInt8] = []

    // MARK: - Static Header Markers

    private static let staticMarkers: Set<String> = [
        CollectorFrameMarkers.hostname,
        CollectorFrameMarkers.osRelease,
        CollectorFrameMarkers.uname,
        CollectorFrameMarkers.cpuInfo,
        CollectorFrameMarkers.ips,
        CollectorFrameMarkers.vnstatCheck,
        CollectorFrameMarkers.containerRuntime
    ]

    private static let outerMarkers: Set<String> = [
        CollectorFrameMarkers.staticBegin,
        CollectorFrameMarkers.staticEnd,
        CollectorFrameMarkers.frameBegin,
        CollectorFrameMarkers.frameEnd
    ]

    private static let pseudoFilesystemExact: Set<String> = [
        "tmpfs", "devtmpfs", "squashfs", "overlay", "proc", "sysfs",
        "efivarfs", "fuse.lxcfs", "autofs", "devpts", "nsfs", "mqueue",
        "hugetlbfs", "debugfs", "tracefs", "securityfs", "pstore",
        "configfs", "fusectl", "binfmt_misc", "ramfs", "rpc_pipefs", "bpf",
        "devfs", "volfs", "devicefs"
    ]

    public init() {
        scratchDiskRows.reserveCapacity(16)
    }

    // MARK: - MetricsFrameParsing

    public func resetState() {
        previousRemoteTimestampMs = nil
        previousUptimeSeconds = nil
        previousLocalTimestamp = nil
        previousAggregateCpu = nil
        previousPerCoreFlat.removeAll(keepingCapacity: true)
        previousPerCoreOverflow.removeAll(keepingCapacity: true)
        previousNetCounters.removeAll(keepingCapacity: true)
        sessionNetTotals.removeAll(keepingCapacity: true)
        previousDiskSectors.removeAll(keepingCapacity: true)
        cachedDiskMounts.removeAll(keepingCapacity: true)
        cachedVnstat = nil
        cachedContainers = .unavailable
        cachedContainerStats.removeAll(keepingCapacity: true)
        previousGpuTimeMs = nil
        previousIntelRc6Ms.removeAll(keepingCapacity: true)
        previousDrmFdinfo.removeAll(keepingCapacity: true)
    }

    // MARK: - One-Shot Static Header Parser

    public nonisolated func parseStaticHeader(_ rawText: String, sshTargetHost: String) throws -> StaticSystemInfo {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MetricsParserError.emptyInput
        }

        let sections = Self.splitSections(trimmed, validMarkers: Self.staticMarkers)
        guard !sections.isEmpty else {
            throw MetricsParserError.missingSections
        }

        let hostname = Self.firstNonEmptyLine(in: sections[CollectorFrameMarkers.hostname]) ?? sshTargetHost
        let (osName, osVersion) = Self.parseOSRelease(sections[CollectorFrameMarkers.osRelease] ?? "")
        let (kernelVersion, architecture) = Self.parseUname(sections[CollectorFrameMarkers.uname] ?? "")
        let (cpuModel, physicalCores, logicalCores) = Self.parseCPUInfo(sections[CollectorFrameMarkers.cpuInfo] ?? "")
        let interfaceIPs = Self.parseInterfaceIPs(sections[CollectorFrameMarkers.ips] ?? "")
        let vnstatFlag = Self.firstNonEmptyLine(in: sections[CollectorFrameMarkers.vnstatCheck])?.lowercased()
        let hasVnstat = (vnstatFlag == "1" || vnstatFlag == "true")
        let runtimeRaw = Self.firstNonEmptyLine(in: sections[CollectorFrameMarkers.containerRuntime])?.lowercased() ?? ""
        let containerRuntime = ContainerRuntimeKind(rawValue: runtimeRaw)

        return StaticSystemInfo(
            hostname: hostname,
            osName: osName,
            osVersion: osVersion,
            kernelVersion: kernelVersion,
            architecture: architecture,
            cpuModel: cpuModel,
            physicalCores: physicalCores,
            logicalCores: logicalCores,
            sshTargetHost: sshTargetHost,
            interfaceIPs: interfaceIPs,
            hasVnstat: hasVnstat,
            containerRuntime: containerRuntime
        )
    }

    // MARK: - Hot-Path Single-Pass UTF-8 Metric Frame Parser

    public func parseMetricFrame(
        _ rawText: String,
        timestamp: Date,
        latencyMs: Double?,
        includeVirtualNetwork: Bool
    ) throws -> ParsedMetricFrame {
        var mutableCopy = rawText
        return try mutableCopy.withUTF8 { buf in
            try parseMetricFrameBytes(
                buf: buf,
                timestamp: timestamp,
                latencyMs: latencyMs,
                includeVirtualNetwork: includeVirtualNetwork
            )
        }
    }

    private func parseMetricFrameBytes(
        buf: UnsafeBufferPointer<UInt8>,
        timestamp: Date,
        latencyMs: Double?,
        includeVirtualNetwork: Bool
    ) throws -> ParsedMetricFrame {
        guard let base = buf.baseAddress, buf.count > 0 else {
            throw MetricsParserError.emptyInput
        }
        let totalLen = buf.count

        // Quick check for all-whitespace input
        var hasNonWS = false
        for i in 0..<totalLen {
            let b = base[i]
            if b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D {
                hasNonWS = true
                break
            }
        }
        guard hasNonWS else {
            throw MetricsParserError.emptyInput
        }

        // Accumulators for single-pass parsing
        var sawAnySection = false
        var section: FrameSection = .none

        var remoteTimestampMs: Int64?
        var uptimeSeconds: Double = 0
        var gotUptime = false

        var load1: Double = 0
        var load5: Double = 0
        var load15: Double = 0
        var loadRunningThreads: Int?
        var loadTotalThreads: Int?
        var gotLoadAvg = false

        var aggregateCpu: CpuJiffies?
        var directCpuPct: DirectCpuPercent?
        var maxCoreID = -1
        var perCoreOverflow: [Int: CpuJiffies] = [:]
        var procsRunning: Int?
        var procsBlocked: Int?
        for i in 0..<scratchPerCoreFlat.count {
            scratchPerCoreFlat[i] = nil
        }

        // MemInfo 8 stack variables (zero Dictionary!)
        var memTotal: UInt64 = 0
        var memFree: UInt64 = 0
        var memAvailable: UInt64 = 0
        var hasMemAvailable = false
        var memBuffers: UInt64 = 0
        var memCached: UInt64 = 0
        var memSReclaimable: UInt64 = 0
        var swapTotal: UInt64 = 0
        var swapFree: UInt64 = 0

        // NetDev raw pairs parsed in pass 1 (dt computed after timestamp/uptime)
        var rawNetRows: [(name: String, rx: UInt64, tx: UInt64)] = []
        rawNetRows.reserveCapacity(12)

        // DiskStats rows
        scratchDiskRows.removeAll(keepingCapacity: true)

        // DF mounts
        var sawDFSection = false
        var dfHasTypeColumn: Bool?
        var dfBlockMultiplier: UInt64 = 1
        var parsedDiskMounts: [DiskMountMetrics] = []
        var seenMountPoints: Set<String> = []

        // Processes & Threads
        var totalProcesses: Int?
        var totalThreads: Int?
        var topProcesses: [ProcessEntry] = []
        topProcesses.reserveCapacity(20)
        var seenPIDs: Set<Int> = []

        // vnstat
        scratchVnstatBytes.removeAll(keepingCapacity: true)

        // Containers
        var sawContainersSection = false
        var parsedContainerRuntime: ContainerRuntimeKind?
        var parsedContainerStatusRaw: String?
        var parsedContainerError: String?
        var parsedContainerRows: [ContainerEntry] = []
        var seenContainerIDs: Set<String> = []
        var sawContainerStatsSection = false
        var parsedContainerStats: [String: ContainerResourceSample] = [:]

        // GPU telemetry
        var sawGpuSection = false
        var gpuTimeMs: Int64?
        var rawGpuDevs: [RawGpuDev] = []
        var seenGpuSlots: Set<String> = []
        var intelSysfsBySlot: [String: RawIntelSysfs] = [:]
        var igtHeaderBySlot: [String: String] = [:]
        var igtRowBySlot: [String: String] = [:]
        var fdinfoRows: [RawFdinfoRow] = []
        var amdSysfsBySlot: [String: RawAmdSysfs] = [:]
        var nvidiaRows: [RawNvidiaRow] = []
        var darwinGpuRows: [RawDarwinGpuRow] = []

        // Thermal telemetry
        var rawThermalRows: [RawThermalRow] = []

        // Single-pass SIMD `memchr` line loop
        var pos = 0
        while pos < totalLen {
            let lineEnd: Int
            let nextPos: Int
            if let nlPtr = memchr(base + pos, 0x0A, totalLen - pos) {
                let nlIdx = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
                lineEnd = (nlIdx > pos && base[nlIdx - 1] == 0x0D) ? (nlIdx - 1) : nlIdx
                nextPos = nlIdx + 1
            } else {
                lineEnd = (totalLen > pos && base[totalLen - 1] == 0x0D) ? (totalLen - 1) : totalLen
                nextPos = totalLen
            }

            let tStart = Self.skipWS(base, from: pos, end: lineEnd)
            let tEnd = Self.trimTrailingWS(base, start: tStart, end: lineEnd)
            let tLen = tEnd - tStart

            if tLen > 0 {
                let firstByte = base[tStart]

                // Outer frame markers `===...===` -> skip
                if firstByte == 0x3D && tLen >= 6 && base[tStart + 1] == 0x3D && base[tStart + 2] == 0x3D {
                    pos = nextPos
                    continue
                }

                // Section header markers `---...---`
                if firstByte == 0x2D && tLen >= 8 && base[tStart + 1] == 0x2D && base[tStart + 2] == 0x2D {
                    if let matched = Self.matchFrameSection(base, start: tStart, length: tLen) {
                        section = matched
                        sawAnySection = true
                        if matched == .df {
                            sawDFSection = true
                        } else if matched == .containers {
                            sawContainersSection = true
                        } else if matched == .containerStats {
                            sawContainerStatsSection = true
                        } else if matched == .gpu {
                            sawGpuSection = true
                        }
                        pos = nextPos
                        continue
                    }
                }

                switch section {
                case .none:
                    break

                case .timestamp:
                    if remoteTimestampMs == nil,
                       let val = Self.parseInt64(base, start: tStart, end: tEnd),
                       val > 0 {
                        remoteTimestampMs = val < 10_000_000_000 ? (val * 1000) : val
                    }

                case .uptime:
                    if !gotUptime {
                        gotUptime = true
                        let tokEnd = Self.scanTokenEnd(base, from: tStart, end: tEnd)
                        if let secs = Self.parseDouble(base, start: tStart, end: tokEnd), secs.isFinite {
                            uptimeSeconds = max(0, secs)
                        }
                    }

                case .loadAvg:
                    if !gotLoadAvg {
                        gotLoadAvg = true
                        var c = tStart
                        if let v1 = Self.nextDouble(base, cursor: &c, end: tEnd) { load1 = v1 }
                        if let v5 = Self.nextDouble(base, cursor: &c, end: tEnd) { load5 = v5 }
                        if let v15 = Self.nextDouble(base, cursor: &c, end: tEnd) { load15 = v15 }
                        c = Self.skipWS(base, from: c, end: tEnd)
                        if c < tEnd {
                            let tokEnd = Self.scanTokenEnd(base, from: c, end: tEnd)
                            if let slash = Self.indexOfByte(0x2F, in: base, from: c, end: tokEnd) {
                                loadRunningThreads = Self.parseInt(base, start: c, end: slash)
                                loadTotalThreads = Self.parseInt(base, start: slash + 1, end: tokEnd)
                            }
                        }
                    }

                case .stat:
                    Self.parseProcStatLine(
                        base: base,
                        start: tStart,
                        end: tEnd,
                        aggregate: &aggregateCpu,
                        directPercent: &directCpuPct,
                        perCoreFlat: &scratchPerCoreFlat,
                        maxCoreID: &maxCoreID,
                        perCoreOverflow: &perCoreOverflow,
                        procsRunning: &procsRunning,
                        procsBlocked: &procsBlocked
                    )

                case .memInfo:
                    Self.parseMemInfoLine(
                        base: base,
                        start: tStart,
                        end: tEnd,
                        memTotal: &memTotal,
                        memFree: &memFree,
                        memAvailable: &memAvailable,
                        hasMemAvailable: &hasMemAvailable,
                        memBuffers: &memBuffers,
                        memCached: &memCached,
                        memSReclaimable: &memSReclaimable,
                        swapTotal: &swapTotal,
                        swapFree: &swapFree
                    )

                case .netDev:
                    if let colon = Self.indexOfByte(0x3A, in: base, from: tStart, end: tEnd) {
                        let nameEnd = Self.trimTrailingWS(base, start: tStart, end: colon)
                        if nameEnd > tStart {
                            var c = colon + 1
                            if let rx = Self.nextUInt64(base, cursor: &c, end: tEnd) {
                                // Skip fields 1..7 (7 tokens), read field 8 (txBytes)
                                var ok = true
                                for _ in 0..<7 {
                                    if !Self.skipToken(base, cursor: &c, end: tEnd) {
                                        ok = false
                                        break
                                    }
                                }
                                if ok, let tx = Self.nextUInt64(base, cursor: &c, end: tEnd) {
                                    let ifaceName = Self.makeString(base, start: tStart, end: nameEnd)
                                    rawNetRows.append((ifaceName, rx, tx))
                                }
                            }
                        }
                    }

                case .diskStats:
                    var c = tStart
                    // Skip major (0), minor (1)
                    if Self.skipToken(base, cursor: &c, end: tEnd),
                       Self.skipToken(base, cursor: &c, end: tEnd) {
                        c = Self.skipWS(base, from: c, end: tEnd)
                        let nameStart = c
                        let nameEnd = Self.scanTokenEnd(base, from: nameStart, end: tEnd)
                        c = nameEnd
                        // Skip reads_completed (3), reads_merged (4), read sectors_read (5)
                        if nameEnd > nameStart,
                           Self.skipToken(base, cursor: &c, end: tEnd),
                           Self.skipToken(base, cursor: &c, end: tEnd),
                           let readSectors = Self.nextUInt64(base, cursor: &c, end: tEnd),
                           // Skip time_reading (6), writes_completed (7), writes_merged (8), read sectors_written (9)
                           Self.skipToken(base, cursor: &c, end: tEnd),
                           Self.skipToken(base, cursor: &c, end: tEnd),
                           Self.skipToken(base, cursor: &c, end: tEnd),
                           let writeSectors = Self.nextUInt64(base, cursor: &c, end: tEnd) {
                            let devName = Self.makeString(base, start: nameStart, end: nameEnd)
                            scratchDiskRows.append(DiskStatRow(
                                name: devName,
                                readSectors: readSectors,
                                writeSectors: writeSectors
                            ))
                        }
                    }

                case .df:
                    Self.parseDFLine(
                        base: base,
                        start: tStart,
                        end: tEnd,
                        hasTypeColumn: &dfHasTypeColumn,
                        blockMultiplier: &dfBlockMultiplier,
                        mounts: &parsedDiskMounts,
                        seenMountPoints: &seenMountPoints
                    )

                case .procs:
                    Self.parseProcsLine(
                        base: base,
                        start: tStart,
                        end: tEnd,
                        totalProcesses: &totalProcesses,
                        totalThreads: &totalThreads,
                        entries: &topProcesses,
                        seenPIDs: &seenPIDs
                    )

                case .vnstat:
                    scratchVnstatBytes.append(contentsOf: UnsafeBufferPointer(start: base + tStart, count: tLen))

                case .containers:
                    let rawLine = Self.makeString(base, start: tStart, end: tEnd)
                    Self.parseContainerLine(
                        rawLine,
                        runtime: &parsedContainerRuntime,
                        statusRaw: &parsedContainerStatusRaw,
                        errorDetail: &parsedContainerError,
                        entries: &parsedContainerRows,
                        seenIDs: &seenContainerIDs
                    )

                case .containerStats:
                    let rawLine = Self.makeString(base, start: tStart, end: tEnd)
                    Self.parseContainerStatsLine(rawLine, into: &parsedContainerStats)

                case .gpu:
                    let rawLine = Self.makeString(base, start: tStart, end: tEnd)
                    Self.parseGpuLine(
                        rawLine,
                        timeMs: &gpuTimeMs,
                        devs: &rawGpuDevs,
                        seenSlots: &seenGpuSlots,
                        intelSysfs: &intelSysfsBySlot,
                        igtHeaders: &igtHeaderBySlot,
                        igtRows: &igtRowBySlot,
                        fdinfoRows: &fdinfoRows,
                        amdSysfs: &amdSysfsBySlot,
                        nvidiaRows: &nvidiaRows,
                        darwinRows: &darwinGpuRows
                    )

                case .thermal:
                    let rawLine = Self.makeString(base, start: tStart, end: tEnd)
                    Self.parseThermalLine(rawLine, into: &rawThermalRows)
                }
            }

            pos = nextPos
        }

        guard sawAnySection else {
            throw MetricsParserError.missingSections
        }

        // Compute delta time
        let dt = computeDeltaSeconds(
            remoteTimestampMs: remoteTimestampMs,
            uptimeSeconds: uptimeSeconds,
            localTimestamp: timestamp
        )

        // CPU metrics
        let cpuMetrics = computeCpuMetrics(
            aggregate: aggregateCpu,
            directPercent: directCpuPct,
            maxCoreID: maxCoreID,
            perCoreOverflow: perCoreOverflow,
            load1: load1,
            load5: load5,
            load15: load15
        )

        // Memory metrics
        let cached = memCached &+ memSReclaimable
        let available: UInt64 = hasMemAvailable
            ? min(memTotal, memAvailable)
            : min(memTotal, memFree &+ memBuffers &+ cached)
        let used = memTotal >= available ? (memTotal - available) : 0
        let swapUsed = swapTotal >= swapFree ? (swapTotal - swapFree) : 0
        let memoryMetrics = MemoryMetrics(
            totalBytes: memTotal,
            usedBytes: used,
            availableBytes: available,
            cachedBytes: cached,
            buffersBytes: memBuffers,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed
        )

        // Optional vnstat JSON (only parsed when emitted, typically once every 60s)
        if !scratchVnstatBytes.isEmpty,
           let parsedVnstat = Self.parseVnstatJSON(Data(scratchVnstatBytes)) {
            cachedVnstat = parsedVnstat
        }

        // Network interfaces delta calculation (replace previous counters each tick so ephemeral veth* interfaces never leak)
        var networkInterfaces: [NetworkInterfaceMetrics] = []
        networkInterfaces.reserveCapacity(rawNetRows.count)
        var nextNetCounters: [String: ByteCounterPair] = [:]
        nextNetCounters.reserveCapacity(rawNetRows.count)
        for row in rawNetRows {
            let rxRate: Double
            let txRate: Double
            let sessionRx: UInt64
            let sessionTx: UInt64

            if let prev = previousNetCounters[row.name] {
                let dRx = Self.safeDelta(row.rx, prev.rx)
                let dTx = Self.safeDelta(row.tx, prev.tx)

                let prevSession = sessionNetTotals[row.name] ?? ByteCounterPair(rx: 0, tx: 0)
                sessionRx = prevSession.rx &+ dRx
                sessionTx = prevSession.tx &+ dTx
                sessionNetTotals[row.name] = ByteCounterPair(rx: sessionRx, tx: sessionTx)

                if dt > 0 {
                    let invDt = 1.0 / dt
                    rxRate = Double(dRx) * invDt
                    txRate = Double(dTx) * invDt
                } else {
                    rxRate = 0
                    txRate = 0
                }
            } else {
                rxRate = 0
                txRate = 0
                sessionRx = 0
                sessionTx = 0
                sessionNetTotals[row.name] = ByteCounterPair(rx: 0, tx: 0)
            }

            nextNetCounters[row.name] = ByteCounterPair(rx: row.rx, tx: row.tx)

            networkInterfaces.append(
                NetworkInterfaceMetrics(
                    name: row.name,
                    isVirtual: Self.isVirtualInterface(row.name),
                    rxBytesPerSec: rxRate,
                    txBytesPerSec: txRate,
                    bootRxBytes: row.rx,
                    bootTxBytes: row.tx,
                    sessionRxBytes: sessionRx,
                    sessionTxBytes: sessionTx
                )
            )
        }
        previousNetCounters = nextNetCounters
        // Prune vanished ephemeral virtual interfaces (e.g. destroyed Docker veth* pairs) from session totals
        if !rawNetRows.isEmpty && sessionNetTotals.count > nextNetCounters.count {
            sessionNetTotals = sessionNetTotals.filter { name, _ in
                nextNetCounters[name] != nil || !Self.isVirtualInterface(name)
            }
        }
        let networkMetrics = NetworkMetrics(interfaces: networkInterfaces, vnstat: cachedVnstat)

        // Disk mounts (use cached mounts when `---DF---` is skipped between 10s intervals)
        if sawDFSection {
            cachedDiskMounts = parsedDiskMounts
        }
        let diskMounts = sawDFSection ? parsedDiskMounts : cachedDiskMounts

        // Disk I/O delta calculation
        let diskIO = computeDiskIO(rows: scratchDiskRows, dt: dt)

        // Process & thread summary
        let runningThreads = procsRunning ?? loadRunningThreads ?? 0
        let blockedThreads = procsBlocked ?? 0
        let resolvedTotalThreads = totalThreads
            ?? loadTotalThreads
            ?? topProcesses.reduce(0) { $0 + $1.threadCount }
        let resolvedTotalProcesses = totalProcesses ?? topProcesses.count

        let processSummary = ProcessThreadSummary(
            totalProcesses: max(0, resolvedTotalProcesses),
            totalThreads: max(0, resolvedTotalThreads),
            runningThreads: max(0, runningThreads),
            blockedThreads: max(0, blockedThreads)
        )

        // Containers (cached between 6s ps ticks and 10s async stats ticks)
        if sawContainerStatsSection {
            cachedContainerStats = parsedContainerStats
        }
        if sawContainersSection {
            let runtime = parsedContainerRuntime ?? cachedContainers.runtime
            let availability: ContainerStatusAvailability
            if parsedContainerStatusRaw == "ok" {
                availability = .ok
            } else if parsedContainerStatusRaw == "error" {
                availability = Self.classifyContainerError(parsedContainerError ?? "")
            } else if runtime != nil {
                availability = .ok
            } else {
                availability = .unavailable
            }
            cachedContainers = ContainerSummary(
                runtime: runtime,
                availability: availability,
                errorDetail: availability == .ok ? nil : parsedContainerError,
                containers: parsedContainerRows
            )
            if availability != .ok || parsedContainerRows.isEmpty {
                cachedContainerStats.removeAll(keepingCapacity: true)
            }
        }
        let resolvedContainers = Self.mergeContainerStats(
            summary: cachedContainers,
            statsByID: cachedContainerStats
        )

        // GPU telemetry resolution
        let gpuSummary: GPUSummary
        if sawGpuSection {
            gpuSummary = resolveGPUMetrics(
                gpuTimeMs: gpuTimeMs,
                fallbackDtSeconds: dt,
                devs: rawGpuDevs,
                intelSysfs: intelSysfsBySlot,
                igtHeaders: igtHeaderBySlot,
                igtRows: igtRowBySlot,
                fdinfoRows: fdinfoRows,
                amdSysfs: amdSysfsBySlot,
                nvidiaRows: nvidiaRows,
                darwinRows: darwinGpuRows
            )
        } else {
            gpuSummary = .empty
        }

        // Thermal telemetry resolution (merges hwmon/thermal_zone/Darwin thermal with GPU temps)
        let thermalMetrics = Self.resolveThermalMetrics(
            rawRows: rawThermalRows,
            gpus: gpuSummary
        )

        // Commit timestamp state
        previousRemoteTimestampMs = remoteTimestampMs
        if uptimeSeconds > 0 {
            previousUptimeSeconds = uptimeSeconds
        }
        previousLocalTimestamp = timestamp

        let snapshot = MetricSnapshot(
            timestamp: timestamp,
            uptimeSeconds: uptimeSeconds,
            latencyMs: latencyMs,
            cpu: cpuMetrics,
            memory: memoryMetrics,
            network: networkMetrics,
            diskMounts: diskMounts,
            diskIO: diskIO,
            processSummary: processSummary,
            topProcesses: topProcesses,
            containers: resolvedContainers,
            gpus: gpuSummary,
            thermal: thermalMetrics
        )

        let point = snapshot.toTimeSeriesPoint(includeVirtualNetwork: includeVirtualNetwork)
        return ParsedMetricFrame(snapshot: snapshot, point: point)
    }

    // MARK: - Zero-Allocation ASCII Classification Helpers

    public nonisolated static func isVirtualInterface(_ name: String) -> Bool {
        var copy = name
        return copy.withUTF8 { buf in
            guard let base = buf.baseAddress, buf.count >= 2 else { return false }
            let n = buf.count
            let c0 = asciiLower(base[0])
            let c1 = asciiLower(base[1])

            switch c0 {
            case 0x61: // 'a' -> macOS "awdl", "anpi", "ap<digit>"
                return hasASCIIPrefix(base, n, "awdl")
                    || hasASCIIPrefix(base, n, "anpi")
                    || (n >= 3 && c1 == 0x70 && base[2] >= 0x30 && base[2] <= 0x39)
            case 0x6C: // 'l' -> "lo", "lo0", macOS "llw"
                return (c1 == 0x6F && (n == 2 || (base[2] >= 0x30 && base[2] <= 0x39)))
                    || hasASCIIPrefix(base, n, "llw")
            case 0x64: // 'd' -> "docker"
                return hasASCIIPrefix(base, n, "docker")
            case 0x62: // 'b' -> "br-", macOS "bridge"
                return (n >= 3 && c1 == 0x72 && base[2] == 0x2D)
                    || hasASCIIPrefix(base, n, "bridge")
            case 0x76: // 'v' -> "veth", "virbr", macOS "vmenet"
                return hasASCIIPrefix(base, n, "veth")
                    || hasASCIIPrefix(base, n, "virbr")
                    || hasASCIIPrefix(base, n, "vmenet")
            case 0x63: // 'c' -> "cni", "cali"
                return hasASCIIPrefix(base, n, "cni") || hasASCIIPrefix(base, n, "cali")
            case 0x66: // 'f' -> "flannel", macOS "feth"
                return hasASCIIPrefix(base, n, "flannel") || hasASCIIPrefix(base, n, "feth")
            case 0x67: // 'g' -> macOS "gif"
                return hasASCIIPrefix(base, n, "gif")
            case 0x69: // 'i' -> macOS "ipsec"
                return hasASCIIPrefix(base, n, "ipsec")
            case 0x6E: // 'n' -> macOS "nan"
                return hasASCIIPrefix(base, n, "nan")
            case 0x73: // 's' -> macOS "stf"
                return hasASCIIPrefix(base, n, "stf")
            case 0x74: // 't' -> "tun", "tap", "tailscale"
                return hasASCIIPrefix(base, n, "tun")
                    || hasASCIIPrefix(base, n, "tap")
                    || hasASCIIPrefix(base, n, "tailscale")
            case 0x75: // 'u' -> macOS "utun"
                return hasASCIIPrefix(base, n, "utun")
            case 0x77: // 'w' -> "wg"
                return c1 == 0x67
            case 0x78: // 'x' -> macOS "xhc"
                return hasASCIIPrefix(base, n, "xhc")
            case 0x70: // 'p' -> "podman"
                return hasASCIIPrefix(base, n, "podman")
            case 0x6B: // 'k' -> "kube"
                return hasASCIIPrefix(base, n, "kube")
            default:
                return false
            }
        }
    }

    public nonisolated static func isSystemPseudoFilesystem(
        device: String,
        filesystem: String,
        mountPoint: String = ""
    ) -> Bool {
        let lowerFS = filesystem.lowercased()
        let lowerDev = device.lowercased()

        if lowerDev.hasPrefix("/dev/loop") || lowerDev == "tmpfs" || lowerDev == "devtmpfs" || lowerDev == "udev" || lowerDev == "overlay" || lowerDev == "none" {
            return true
        }
        if pseudoFilesystemExact.contains(lowerFS) {
            return true
        }
        if lowerFS.hasPrefix("cgroup") {
            return true
        }
        if !mountPoint.isEmpty {
            if mountPoint.hasPrefix("/System/Volumes/")
                || mountPoint.hasPrefix("/private/var/vm")
                || mountPoint == "/dev" {
                return true
            }
        }
        return false
    }

    // MARK: - Inline Section Line Parsers

    @inline(__always)
    private nonisolated static func matchFrameSection(
        _ base: UnsafePointer<UInt8>,
        start: Int,
        length: Int
    ) -> FrameSection? {
        // Every frame marker is `---<NAME>---` (length >= 8)
        guard length >= 8,
              base[start + length - 1] == 0x2D,
              base[start + length - 2] == 0x2D,
              base[start + length - 3] == 0x2D else {
            return nil
        }
        let bodyStart = start + 3
        let bodyLen = length - 6
        switch bodyLen {
        case 2:
            if equalsASCII(base, bodyStart, bodyLen, "DF") { return .df }
        case 3:
            if equalsASCII(base, bodyStart, bodyLen, "GPU") { return .gpu }
        case 4:
            if equalsASCII(base, bodyStart, bodyLen, "STAT") { return .stat }
        case 5:
            if equalsASCII(base, bodyStart, bodyLen, "PROCS") { return .procs }
        case 6:
            if equalsASCII(base, bodyStart, bodyLen, "UPTIME") { return .uptime }
            if equalsASCII(base, bodyStart, bodyLen, "NETDEV") { return .netDev }
            if equalsASCII(base, bodyStart, bodyLen, "VNSTAT") { return .vnstat }
        case 7:
            if equalsASCII(base, bodyStart, bodyLen, "LOADAVG") { return .loadAvg }
            if equalsASCII(base, bodyStart, bodyLen, "MEMINFO") { return .memInfo }
            if equalsASCII(base, bodyStart, bodyLen, "THERMAL") { return .thermal }
        case 9:
            if equalsASCII(base, bodyStart, bodyLen, "TIMESTAMP") { return .timestamp }
            if equalsASCII(base, bodyStart, bodyLen, "DISKSTATS") { return .diskStats }
        case 10:
            if equalsASCII(base, bodyStart, bodyLen, "CONTAINERS") { return .containers }
        case 15:
            if equalsASCII(base, bodyStart, bodyLen, "CONTAINER_STATS") { return .containerStats }
        default:
            break
        }
        return nil
    }

    @inline(__always)
    private nonisolated static func parseProcStatLine(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        aggregate: inout CpuJiffies?,
        directPercent: inout DirectCpuPercent?,
        perCoreFlat: inout ContiguousArray<CpuJiffies?>,
        maxCoreID: inout Int,
        perCoreOverflow: inout [Int: CpuJiffies],
        procsRunning: inout Int?,
        procsBlocked: inout Int?
    ) {
        let tokEnd = scanTokenEnd(base, from: start, end: end)
        let labelLen = tokEnd - start
        guard labelLen >= 3, tokEnd < end else { return }

        // Direct percentage sample (emitted by remote macOS `iostat -C`: "cpu_pct <user> <sys> <idle>")
        if labelLen == 7 && equalsASCII(base, start, 7, "cpu_pct") {
            var c = tokEnd
            if let user = nextDouble(base, cursor: &c, end: end),
               let sys = nextDouble(base, cursor: &c, end: end),
               let idle = nextDouble(base, cursor: &c, end: end) {
                directPercent = DirectCpuPercent(user: user, system: sys, idle: idle)
            }
            return
        }

        // "cpu" or "cpu<N>"
        if base[start] == 0x63 && base[start + 1] == 0x70 && base[start + 2] == 0x75 {
            var c = tokEnd
            guard let user = nextUInt64(base, cursor: &c, end: end),
                  let nice = nextUInt64(base, cursor: &c, end: end),
                  let sys = nextUInt64(base, cursor: &c, end: end),
                  let idle = nextUInt64(base, cursor: &c, end: end) else {
                return
            }
            let iowait = nextUInt64(base, cursor: &c, end: end) ?? 0
            let irq = nextUInt64(base, cursor: &c, end: end) ?? 0
            let softirq = nextUInt64(base, cursor: &c, end: end) ?? 0
            let steal = nextUInt64(base, cursor: &c, end: end) ?? 0

            let jiffies = CpuJiffies(
                user: user, nice: nice, system: sys, idle: idle,
                iowait: iowait, irq: irq, softirq: softirq, steal: steal
            )

            if labelLen == 3 {
                aggregate = jiffies
            } else if let coreID = parseInt(base, start: start + 3, end: tokEnd), coreID >= 0 {
                if coreID < 1024 {
                    if coreID >= perCoreFlat.count {
                        perCoreFlat.append(contentsOf: repeatElement(nil, count: coreID - perCoreFlat.count + 1))
                    }
                    perCoreFlat[coreID] = jiffies
                    if coreID > maxCoreID {
                        maxCoreID = coreID
                    }
                } else {
                    perCoreOverflow[coreID] = jiffies
                }
            }
            return
        }

        // "procs_running" / "procs_blocked"
        if labelLen == 13 && base[start] == 0x70 {
            var c = tokEnd
            if equalsASCII(base, start, labelLen, "procs_running") {
                procsRunning = nextInt(base, cursor: &c, end: end)
            } else if equalsASCII(base, start, labelLen, "procs_blocked") {
                procsBlocked = nextInt(base, cursor: &c, end: end)
            }
        }
    }

    @inline(__always)
    private nonisolated static func parseMemInfoLine(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        memTotal: inout UInt64,
        memFree: inout UInt64,
        memAvailable: inout UInt64,
        hasMemAvailable: inout Bool,
        memBuffers: inout UInt64,
        memCached: inout UInt64,
        memSReclaimable: inout UInt64,
        swapTotal: inout UInt64,
        swapFree: inout UInt64
    ) {
        guard let colon = indexOfByte(0x3A, in: base, from: start, end: end) else { return }
        let keyEnd = trimTrailingWS(base, start: start, end: colon)
        let keyLen = keyEnd - start
        guard keyLen >= 6 else { return }

        // Quick first-byte filter: only M, B, C, S keys are needed
        let first = base[start]
        guard first == 0x4D || first == 0x42 || first == 0x43 || first == 0x53 else { return }

        var c = colon + 1
        guard let num = nextUInt64(base, cursor: &c, end: end) else { return }

        // Optional unit token (defaults to kB = 1024)
        c = skipWS(base, from: c, end: end)
        let multiplier: UInt64
        if c < end {
            let uEnd = scanTokenEnd(base, from: c, end: end)
            let uLen = uEnd - c
            if uLen == 1 && asciiLower(base[c]) == 0x62 {
                multiplier = 1
            } else if uLen == 2 && asciiLower(base[c + 1]) == 0x62 {
                switch asciiLower(base[c]) {
                case 0x6D: multiplier = 1024 * 1024 // mb
                case 0x67: multiplier = 1024 * 1024 * 1024 // gb
                default: multiplier = 1024 // kb
                }
            } else {
                multiplier = 1024
            }
        } else {
            multiplier = 1024
        }

        let bytes = num.multipliedReportingOverflow(by: multiplier).partialValue

        switch keyLen {
        case 6:
            if equalsASCII(base, start, keyLen, "Cached") { memCached = bytes }
        case 7:
            if equalsASCII(base, start, keyLen, "MemFree") { memFree = bytes }
            else if equalsASCII(base, start, keyLen, "Buffers") { memBuffers = bytes }
        case 8:
            if equalsASCII(base, start, keyLen, "MemTotal") { memTotal = bytes }
            else if equalsASCII(base, start, keyLen, "SwapFree") { swapFree = bytes }
        case 9:
            if equalsASCII(base, start, keyLen, "SwapTotal") { swapTotal = bytes }
        case 12:
            if equalsASCII(base, start, keyLen, "MemAvailable") {
                memAvailable = bytes
                hasMemAvailable = true
            } else if equalsASCII(base, start, keyLen, "SReclaimable") {
                memSReclaimable = bytes
            }
        default:
            break
        }
    }

    private nonisolated static func parseDFLine(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        hasTypeColumn: inout Bool?,
        blockMultiplier: inout UInt64,
        mounts: inout [DiskMountMetrics],
        seenMountPoints: inout Set<String>
    ) {
        let len = end - start
        // Detect header line ("Filesystem ...")
        if len >= 11 && hasASCIIPrefix(base + start, len, "filesystem") {
            let afterFS = base[start + 10]
            if afterFS == 0x20 || afterFS == 0x09 {
                var c = start + 10
                c = skipWS(base, from: c, end: end)
                let t1End = scanTokenEnd(base, from: c, end: end)
                if t1End - c == 4 && hasASCIIPrefix(base + c, 4, "type") {
                    hasTypeColumn = true
                    c = skipWS(base, from: t1End, end: end)
                    let t2End = scanTokenEnd(base, from: c, end: end)
                    blockMultiplier = dfMultiplier(base, start: c, end: t2End)
                } else {
                    hasTypeColumn = false
                    blockMultiplier = t1End > c ? dfMultiplier(base, start: c, end: t1End) : 1024
                }
                return
            }
        }

        // Tokenize up to 7 leading byte ranges preserving spaces inside trailing mountPoint
        var tStarts = (0, 0, 0, 0, 0, 0, 0)
        var tEnds = (0, 0, 0, 0, 0, 0, 0)
        var tokCount = 0
        var c = start

        withUnsafeMutablePointer(to: &tStarts) { sPtr in
            withUnsafeMutablePointer(to: &tEnds) { ePtr in
                let sBuf = UnsafeMutableRawPointer(sPtr).bindMemory(to: Int.self, capacity: 7)
                let eBuf = UnsafeMutableRawPointer(ePtr).bindMemory(to: Int.self, capacity: 7)

                while c < end && tokCount < 7 {
                    c = skipWS(base, from: c, end: end)
                    guard c < end else { break }
                    sBuf[tokCount] = c
                    if tokCount == 6 {
                        eBuf[tokCount] = end
                        tokCount += 1
                        break
                    }
                    let te = scanTokenEnd(base, from: c, end: end)
                    eBuf[tokCount] = te
                    tokCount += 1
                    c = te
                }
            }
        }

        guard tokCount >= 6 else { return }

        let useTypeColumn: Bool
        let multiplier: UInt64
        if let explicit = hasTypeColumn {
            useTypeColumn = explicit
            multiplier = blockMultiplier
        } else if tokCount >= 7,
                  parseUInt64(base, start: tStarts.2, end: tEnds.2) != nil,
                  parseUInt64(base, start: tStarts.3, end: tEnds.3) != nil,
                  parseUInt64(base, start: tStarts.4, end: tEnds.4) != nil,
                  ((tEnds.5 > tStarts.5 && base[tEnds.5 - 1] == 0x25) || (tEnds.5 - tStarts.5 == 1 && base[tStarts.5] == 0x2D)) {
            useTypeColumn = true
            multiplier = 1
        } else {
            useTypeColumn = false
            multiplier = 1024
        }

        if useTypeColumn {
            guard tokCount >= 7,
                  let total = parseUInt64(base, start: tStarts.2, end: tEnds.2),
                  let used = parseUInt64(base, start: tStarts.3, end: tEnds.3),
                  let available = parseUInt64(base, start: tStarts.4, end: tEnds.4) else {
                return
            }
            let mpEnd = trimTrailingWS(base, start: tStarts.6, end: end)
            guard mpEnd > tStarts.6 else { return }
            let mountPoint = makeString(base, start: tStarts.6, end: mpEnd)
            guard seenMountPoints.insert(mountPoint).inserted else { return }

            let device = makeString(base, start: tStarts.0, end: tEnds.0)
            let fsType = makeString(base, start: tStarts.1, end: tEnds.1)
            mounts.append(DiskMountMetrics(
                device: device,
                mountPoint: mountPoint,
                filesystem: fsType,
                totalBytes: total.multipliedReportingOverflow(by: multiplier).partialValue,
                usedBytes: used.multipliedReportingOverflow(by: multiplier).partialValue,
                availableBytes: available.multipliedReportingOverflow(by: multiplier).partialValue,
                isSystemPseudo: isSystemPseudoFilesystem(device: device, filesystem: fsType, mountPoint: mountPoint)
            ))
        } else {
            guard let total = parseUInt64(base, start: tStarts.1, end: tEnds.1),
                  let used = parseUInt64(base, start: tStarts.2, end: tEnds.2),
                  let available = parseUInt64(base, start: tStarts.3, end: tEnds.3) else {
                return
            }
            let mpEnd = trimTrailingWS(base, start: tStarts.5, end: end)
            guard mpEnd > tStarts.5 else { return }
            let mountPoint = makeString(base, start: tStarts.5, end: mpEnd)
            guard seenMountPoints.insert(mountPoint).inserted else { return }

            let device = makeString(base, start: tStarts.0, end: tEnds.0)
            mounts.append(DiskMountMetrics(
                device: device,
                mountPoint: mountPoint,
                filesystem: "unknown",
                totalBytes: total.multipliedReportingOverflow(by: multiplier).partialValue,
                usedBytes: used.multipliedReportingOverflow(by: multiplier).partialValue,
                availableBytes: available.multipliedReportingOverflow(by: multiplier).partialValue,
                isSystemPseudo: isSystemPseudoFilesystem(device: device, filesystem: "unknown", mountPoint: mountPoint)
            ))
        }
    }

    private nonisolated static func dfMultiplier(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> UInt64 {
        let len = end - start
        if len >= 2 {
            // Look for "1024", "1k"/"1K", or "512"
            for i in start..<end {
                let b = base[i]
                if b == 0x31 { // '1'
                    if i + 3 < end && base[i + 1] == 0x30 && base[i + 2] == 0x32 && base[i + 3] == 0x34 {
                        return 1024
                    }
                    if i + 1 < end && asciiLower(base[i + 1]) == 0x6B {
                        return 1024
                    }
                } else if b == 0x35 { // '5'
                    if i + 2 < end && base[i + 1] == 0x31 && base[i + 2] == 0x32 {
                        return 512
                    }
                }
            }
        }
        return 1
    }

    private nonisolated static func parseProcsLine(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        totalProcesses: inout Int?,
        totalThreads: inout Int?,
        entries: inout [ProcessEntry],
        seenPIDs: inout Set<Int>
    ) {
        let len = end - start
        if len > 12 && equalsASCII(base, start, 12, "PROCS_TOTAL=") {
            let vStart = skipWS(base, from: start + 12, end: end)
            totalProcesses = parseInt(base, start: vStart, end: end)
            return
        }
        if len > 14 && equalsASCII(base, start, 14, "THREADS_TOTAL=") {
            let vStart = skipWS(base, from: start + 14, end: end)
            totalThreads = parseInt(base, start: vStart, end: end)
            return
        }

        // Bare count lines before process rows
        if entries.isEmpty, let bare = parseInt(base, start: start, end: end) {
            if totalProcesses == nil {
                totalProcesses = bare
                return
            } else if totalThreads == nil {
                totalThreads = bare
                return
            }
        }

        guard entries.count < 20 else { return }

        var c = start
        guard let pid = nextInt(base, cursor: &c, end: end),
              let nlwp = nextInt(base, cursor: &c, end: end),
              let cpu = nextDouble(base, cursor: &c, end: end),
              let mem = nextDouble(base, cursor: &c, end: end) else {
            return
        }
        c = skipWS(base, from: c, end: end)
        let userStart = c
        let userEnd = scanTokenEnd(base, from: userStart, end: end)
        guard userEnd > userStart else { return }

        let cmdStart = skipWS(base, from: userEnd, end: end)
        let cmdEnd = trimTrailingWS(base, start: cmdStart, end: end)
        guard cmdEnd > cmdStart else { return }
        guard seenPIDs.insert(pid).inserted else { return }

        entries.append(
            ProcessEntry(
                pid: pid,
                command: makeString(base, start: cmdStart, end: cmdEnd),
                user: makeString(base, start: userStart, end: userEnd),
                threadCount: max(1, nlwp),
                cpuPercent: max(0, cpu),
                memoryPercent: max(0, mem)
            )
        )
    }

    // MARK: - Delta Computations

    private func computeDeltaSeconds(
        remoteTimestampMs: Int64?,
        uptimeSeconds: Double,
        localTimestamp: Date
    ) -> Double {
        if let curr = remoteTimestampMs, let prev = previousRemoteTimestampMs, curr > prev {
            return Double(curr - prev) * 0.001
        }
        if let prevUp = previousUptimeSeconds, uptimeSeconds > prevUp {
            return uptimeSeconds - prevUp
        }
        if let prevLocal = previousLocalTimestamp {
            let localDt = localTimestamp.timeIntervalSince(prevLocal)
            if localDt > 0 {
                return localDt
            }
        }
        return 0
    }

    private func computeCpuMetrics(
        aggregate: CpuJiffies?,
        directPercent: DirectCpuPercent?,
        maxCoreID: Int,
        perCoreOverflow: [Int: CpuJiffies],
        load1: Double,
        load5: Double,
        load15: Double
    ) -> CpuMetrics {
        if let direct = directPercent, aggregate == nil {
            let userPct = Self.clampPercent(direct.user)
            let sysPct = Self.clampPercent(direct.system)
            let idlePct = Self.clampPercent(direct.idle)
            let totalPct = Self.clampPercent(userPct + sysPct)
            return CpuMetrics(
                totalPercent: totalPct,
                userPercent: userPct,
                systemPercent: sysPct,
                iowaitPercent: 0,
                idlePercent: idlePct,
                load1: load1,
                load5: load5,
                load15: load15,
                perCoreUsage: []
            )
        }

        var totalPct = 0.0
        var userPct = 0.0
        var sysPct = 0.0
        var iowaitPct = 0.0
        var idlePct = 100.0

        if let curr = aggregate {
            if let prev = previousAggregateCpu {
                let breakdown = Self.computeCpuBreakdown(previous: prev, current: curr)
                totalPct = breakdown.total
                userPct = breakdown.user
                sysPct = breakdown.system
                iowaitPct = breakdown.iowait
                idlePct = breakdown.idle
            }
            previousAggregateCpu = curr
        }

        let flatLimit = maxCoreID >= 0 ? (maxCoreID + 1) : 0
        var coreUsages: [CoreUsage] = []
        coreUsages.reserveCapacity(flatLimit + perCoreOverflow.count)

        if flatLimit > previousPerCoreFlat.count {
            previousPerCoreFlat.append(contentsOf: repeatElement(nil, count: flatLimit - previousPerCoreFlat.count))
        }

        for coreID in 0..<flatLimit {
            if let curr = scratchPerCoreFlat[coreID] {
                let usage: Double
                if let prev = previousPerCoreFlat[coreID] {
                    usage = Self.computeCpuBreakdown(previous: prev, current: curr).total
                } else {
                    usage = 0.0
                }
                coreUsages.append(CoreUsage(id: coreID, usagePercent: usage))
                previousPerCoreFlat[coreID] = curr
            } else {
                previousPerCoreFlat[coreID] = nil
            }
        }

        if !perCoreOverflow.isEmpty {
            for coreID in perCoreOverflow.keys.sorted() {
                guard let curr = perCoreOverflow[coreID] else { continue }
                let usage = previousPerCoreOverflow[coreID].map {
                    Self.computeCpuBreakdown(previous: $0, current: curr).total
                } ?? 0.0
                coreUsages.append(CoreUsage(id: coreID, usagePercent: usage))
            }
            previousPerCoreOverflow = perCoreOverflow
        } else if !previousPerCoreOverflow.isEmpty {
            previousPerCoreOverflow.removeAll(keepingCapacity: true)
        }

        return CpuMetrics(
            totalPercent: totalPct,
            userPercent: userPct,
            systemPercent: sysPct,
            iowaitPercent: iowaitPct,
            idlePercent: idlePct,
            load1: load1,
            load5: load5,
            load15: load15,
            perCoreUsage: coreUsages
        )
    }

    @inline(__always)
    private nonisolated static func computeCpuBreakdown(
        previous: CpuJiffies,
        current: CpuJiffies
    ) -> (total: Double, user: Double, system: Double, iowait: Double, idle: Double) {
        let dUser = safeDelta(current.user, previous.user) &+ safeDelta(current.nice, previous.nice)
        let dSystem = safeDelta(current.system, previous.system)
            &+ safeDelta(current.irq, previous.irq)
            &+ safeDelta(current.softirq, previous.softirq)
            &+ safeDelta(current.steal, previous.steal)
        let dIowait = safeDelta(current.iowait, previous.iowait)
        let dIdle = safeDelta(current.idle, previous.idle)
        let dTotal = dUser &+ dSystem &+ dIowait &+ dIdle

        guard dTotal > 0 else {
            return (0, 0, 0, 0, 100)
        }

        let invDenom = 100.0 / Double(dTotal)
        let userPct = clampPercent(Double(dUser) * invDenom)
        let sysPct = clampPercent(Double(dSystem) * invDenom)
        let iowaitPct = clampPercent(Double(dIowait) * invDenom)
        let idlePct = clampPercent(Double(dIdle) * invDenom)
        let totalPct = clampPercent(Double(dTotal - dIdle) * invDenom)

        return (totalPct, userPct, sysPct, iowaitPct, idlePct)
    }

    private func computeDiskIO(rows: [DiskStatRow], dt: Double) -> DiskIOMetrics {
        let selectedRows = Self.selectWholeDiskRows(rows)

        var totalReadSectorsDelta: UInt64 = 0
        var totalWriteSectorsDelta: UInt64 = 0

        for row in selectedRows {
            if let prev = previousDiskSectors[row.name], dt > 0 {
                totalReadSectorsDelta &+= Self.safeDelta(row.readSectors, prev.readSectors)
                totalWriteSectorsDelta &+= Self.safeDelta(row.writeSectors, prev.writeSectors)
            }
            previousDiskSectors[row.name] = SectorCounterPair(
                readSectors: row.readSectors,
                writeSectors: row.writeSectors
            )
        }

        guard dt > 0 else {
            return .empty
        }

        let scale = 512.0 / dt
        return DiskIOMetrics(
            readBytesPerSec: Double(totalReadSectorsDelta) * scale,
            writeBytesPerSec: Double(totalWriteSectorsDelta) * scale
        )
    }

    private nonisolated static func selectWholeDiskRows(_ rows: [DiskStatRow]) -> [DiskStatRow] {
        var nonLoopRows: [DiskStatRow] = []
        nonLoopRows.reserveCapacity(rows.count)
        var hasPhysical = false

        for row in rows {
            let name = row.name
            if name.hasPrefix("loop")
                || name.hasPrefix("ram")
                || name.hasPrefix("zram")
                || name.hasPrefix("sr")
                || name.hasPrefix("fd") {
                continue
            }
            if !name.hasPrefix("dm-") && !name.hasPrefix("md") {
                hasPhysical = true
            }
            nonLoopRows.append(row)
        }

        let pool: [DiskStatRow] = if hasPhysical {
            nonLoopRows.filter { !$0.name.hasPrefix("dm-") && !$0.name.hasPrefix("md") }
        } else {
            nonLoopRows
        }

        var nameSet = Set<String>(minimumCapacity: pool.count)
        for row in pool {
            nameSet.insert(row.name)
        }

        return pool.filter { !isPartition($0.name, allDeviceNames: nameSet) }
    }

    private nonisolated static func isPartition(_ name: String, allDeviceNames: Set<String>) -> Bool {
        var idx = name.endIndex
        while idx > name.startIndex {
            let prev = name.index(before: idx)
            if name[prev].isASCII && name[prev].isNumber {
                idx = prev
            } else {
                break
            }
        }

        guard idx < name.endIndex && idx > name.startIndex else {
            return false
        }

        let prefixWithoutDigits = String(name[..<idx])
        if prefixWithoutDigits.hasSuffix("p"), prefixWithoutDigits.count > 1 {
            let parentCandidate = String(prefixWithoutDigits.dropLast())
            if allDeviceNames.contains(parentCandidate) {
                return true
            }
        }

        if allDeviceNames.contains(prefixWithoutDigits) {
            return true
        }

        return false
    }

    // MARK: - vnstat JSON Parser (v1 & v2)

    private struct VnstatEntry: Sendable {
        let year: Int
        let month: Int
        let day: Int
        let rx: UInt64
        let tx: UInt64

        var sortKey: Int {
            year * 10_000 + month * 100 + day
        }
    }

    private nonisolated static func parseVnstatJSON(_ data: Data) -> VnstatSummary? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawInterfaces = root["interfaces"] as? [[String: Any]],
              !rawInterfaces.isEmpty else {
            return nil
        }

        let versionString: String
        if let str = root["jsonversion"] as? String {
            versionString = str
        } else if let num = root["jsonversion"] as? NSNumber {
            versionString = num.stringValue
        } else {
            versionString = "2"
        }

        let unitMultiplier: UInt64 = (versionString == "1") ? 1024 : 1

        struct InterfaceTraffic {
            let name: String
            let isVirtual: Bool
            let latestDay: VnstatEntry?
            let latestMonth: VnstatEntry?
        }

        var parsedInterfaces: [InterfaceTraffic] = []
        for iface in rawInterfaces {
            let name = (iface["name"] as? String)
                ?? (iface["id"] as? String)
                ?? (iface["nick"] as? String)
                ?? ""
            guard !name.isEmpty, let traffic = iface["traffic"] as? [String: Any] else { continue }

            let dayArray = (traffic["day"] as? [[String: Any]])
                ?? (traffic["days"] as? [[String: Any]])
                ?? []
            let monthArray = (traffic["month"] as? [[String: Any]])
                ?? (traffic["months"] as? [[String: Any]])
                ?? []

            parsedInterfaces.append(
                InterfaceTraffic(
                    name: name,
                    isVirtual: isVirtualInterface(name),
                    latestDay: extractLatestVnstatEntry(from: dayArray, multiplier: unitMultiplier),
                    latestMonth: extractLatestVnstatEntry(from: monthArray, multiplier: unitMultiplier)
                )
            )
        }

        guard !parsedInterfaces.isEmpty else { return nil }

        let physical = parsedInterfaces.filter { !$0.isVirtual }
        let selected = physical.isEmpty ? parsedInterfaces : physical

        let newestDayKey = selected.compactMap { $0.latestDay?.sortKey }.max()
        let newestMonthKey = selected.compactMap { $0.latestMonth?.sortKey }.max()

        var todayRx: UInt64 = 0
        var todayTx: UInt64 = 0
        var monthRx: UInt64 = 0
        var monthTx: UInt64 = 0

        for iface in selected {
            if let key = newestDayKey, let day = iface.latestDay, day.sortKey == key {
                todayRx &+= day.rx
                todayTx &+= day.tx
            }
            if let key = newestMonthKey, let month = iface.latestMonth, month.sortKey == key {
                monthRx &+= month.rx
                monthTx &+= month.tx
            }
        }

        return VnstatSummary(
            todayRxBytes: todayRx,
            todayTxBytes: todayTx,
            monthRxBytes: monthRx,
            monthTxBytes: monthTx,
            interfaceName: selected.count == 1 ? selected[0].name : nil
        )
    }

    private nonisolated static func extractLatestVnstatEntry(
        from array: [[String: Any]],
        multiplier: UInt64
    ) -> VnstatEntry? {
        var best: VnstatEntry?
        for item in array {
            guard let rxRaw = uint64Value(item["rx"]),
                  let txRaw = uint64Value(item["tx"]) else {
                continue
            }
            let dateObj = item["date"] as? [String: Any]
            let entry = VnstatEntry(
                year: intValue(dateObj?["year"]) ?? 0,
                month: intValue(dateObj?["month"]) ?? 0,
                day: intValue(dateObj?["day"]) ?? 0,
                rx: rxRaw.multipliedReportingOverflow(by: multiplier).partialValue,
                tx: txRaw.multipliedReportingOverflow(by: multiplier).partialValue
            )
            if let currentBest = best {
                if entry.sortKey >= currentBest.sortKey {
                    best = entry
                }
            } else {
                best = entry
            }
        }
        return best
    }

    private nonisolated static func uint64Value(_ value: Any?) -> UInt64? {
        if let u = value as? UInt64 { return u }
        if let i = value as? Int, i >= 0 { return UInt64(i) }
        if let n = value as? NSNumber {
            let v = n.int64Value
            return v >= 0 ? UInt64(v) : nil
        }
        if let s = value as? String { return UInt64(s) }
        return nil
    }

    private nonisolated static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    // MARK: - Static Header Sub-Parsers (Executed Once per Connection)

    private nonisolated static func splitSections(_ text: String, validMarkers: Set<String>) -> [String: String] {
        var result: [String: [String]] = [:]
        var currentSection: String?

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if outerMarkers.contains(trimmed) {
                continue
            }
            if validMarkers.contains(trimmed) {
                currentSection = trimmed
                if result[trimmed] == nil {
                    result[trimmed] = []
                }
                continue
            }
            if let section = currentSection {
                result[section, default: []].append(line)
            }
        }

        return result.mapValues { $0.joined(separator: "\n") }
    }

    private nonisolated static func firstNonEmptyLine(in text: String?) -> String? {
        guard let text else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private nonisolated static func parseOSRelease(_ raw: String) -> (osName: String, osVersion: String) {
        var kv: [String: String] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2 && ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) {
                value = String(value.dropFirst().dropLast())
            }
            value = value.replacingOccurrences(of: "\\\"", with: "\"")
            kv[key] = value
        }

        if let prettyName = kv["PRETTY_NAME"], !prettyName.isEmpty {
            return (prettyName, kv["VERSION_ID"] ?? kv["VERSION"] ?? "")
        }
        if let name = kv["NAME"], !name.isEmpty {
            return (name, kv["VERSION"] ?? kv["VERSION_ID"] ?? "")
        }
        return ("Linux", kv["VERSION"] ?? kv["VERSION_ID"] ?? "")
    }

    private nonisolated static func parseUname(_ raw: String) -> (kernel: String, arch: String) {
        let lines = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if lines.count >= 2 {
            return (lines[0], lines[1])
        } else if let first = lines.first {
            let parts = first.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 2 {
                return (parts[0], parts[1])
            }
            return (first, "unknown")
        }
        return ("unknown", "unknown")
    }

    private nonisolated static func parseCPUInfo(_ raw: String) -> (model: String, physicalCores: Int, logicalCores: Int) {
        var structuredModel: String?
        var structuredPhysical: Int?
        var structuredLogical: Int?

        var rawModel: String?
        var rawCpuCores: Int?
        var processorCount = 0
        var currentPhysicalId: String?
        var uniqueCorePairs: Set<String> = []

        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                currentPhysicalId = nil
                continue
            }

            if let eqIdx = trimmed.firstIndex(of: "="), !trimmed.contains(":") || eqIdx < trimmed.firstIndex(of: ":")! {
                let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                switch key {
                case "model_name":
                    if !value.isEmpty { structuredModel = value }
                case "physical_cores":
                    if let n = Int(value), n > 0 { structuredPhysical = n }
                case "logical_cores":
                    if let n = Int(value), n > 0 { structuredLogical = n }
                default:
                    break
                }
                continue
            }

            if let colonIdx = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                switch key {
                case "model name", "model", "hardware":
                    if rawModel == nil && !value.isEmpty {
                        rawModel = value
                    }
                case "processor":
                    processorCount += 1
                case "physical id":
                    currentPhysicalId = value
                case "core id":
                    if let pid = currentPhysicalId {
                        uniqueCorePairs.insert("\(pid):\(value)")
                    }
                case "cpu cores":
                    if rawCpuCores == nil, let n = Int(value), n > 0 {
                        rawCpuCores = n
                    }
                default:
                    break
                }
            }
        }

        let model = structuredModel ?? rawModel ?? "Unknown CPU"
        let logical = structuredLogical ?? (processorCount > 0 ? processorCount : 1)
        let physical = structuredPhysical
            ?? (!uniqueCorePairs.isEmpty ? uniqueCorePairs.count : nil)
            ?? rawCpuCores
            ?? logical

        return (model, max(1, physical), max(1, logical))
    }

    private nonisolated static func parseInterfaceIPs(_ raw: String) -> [String] {
        var ips: [String] = []
        var seen: Set<String> = []

        func appendIfValid(_ candidate: String) {
            var ip = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if let slashIdx = ip.firstIndex(of: "/") {
                ip = String(ip[..<slashIdx])
            }
            if let zoneIdx = ip.firstIndex(of: "%") {
                ip = String(ip[..<zoneIdx])
            }
            guard !ip.isEmpty else { return }
            let lower = ip.lowercased()
            if lower == "::1" || lower.hasPrefix("127.") || lower.hasPrefix("169.254.") {
                return
            }
            if lower.hasPrefix("fe8") || lower.hasPrefix("fe9") || lower.hasPrefix("fea") || lower.hasPrefix("feb") {
                return
            }
            guard isPlausibleIPAddress(ip) else { return }
            if seen.insert(ip).inserted {
                ips.append(ip)
            }
        }

        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.count >= 4, tokens[0].hasSuffix(":"), (tokens[2] == "inet" || tokens[2] == "inet6") {
                if tokens[1] == "lo" { continue }
                appendIfValid(tokens[3])
            } else {
                for token in tokens {
                    appendIfValid(token)
                }
            }
        }

        return ips
    }

    private nonisolated static func isPlausibleIPAddress(_ value: String) -> Bool {
        if value.contains(":") {
            return value.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        let octets = value.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy { UInt8($0) != nil }
    }

    // MARK: - Zero-Allocation UTF-8 Byte Primitive Scanners

    @inline(__always)
    private nonisolated static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private nonisolated static func isASCIIWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09
    }

    @inline(__always)
    private nonisolated static func skipWS(_ base: UnsafePointer<UInt8>, from start: Int, end: Int) -> Int {
        var i = start
        while i < end && isASCIIWS(base[i]) {
            i &+= 1
        }
        return i
    }

    @inline(__always)
    private nonisolated static func trimTrailingWS(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> Int {
        var i = end
        while i > start && isASCIIWS(base[i - 1]) {
            i &-= 1
        }
        return i
    }

    @inline(__always)
    private nonisolated static func scanTokenEnd(_ base: UnsafePointer<UInt8>, from start: Int, end: Int) -> Int {
        var i = start
        while i < end && !isASCIIWS(base[i]) {
            i &+= 1
        }
        return i
    }

    @inline(__always)
    private nonisolated static func skipToken(_ base: UnsafePointer<UInt8>, cursor: inout Int, end: Int) -> Bool {
        let s = skipWS(base, from: cursor, end: end)
        guard s < end else {
            cursor = end
            return false
        }
        cursor = scanTokenEnd(base, from: s, end: end)
        return true
    }

    @inline(__always)
    private nonisolated static func indexOfByte(
        _ needle: UInt8,
        in base: UnsafePointer<UInt8>,
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end else { return nil }
        if let found = memchr(base + start, Int32(needle), end - start) {
            return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
        }
        return nil
    }

    @inline(__always)
    private nonisolated static func equalsASCII(
        _ base: UnsafePointer<UInt8>,
        _ start: Int,
        _ length: Int,
        _ literal: StaticString
    ) -> Bool {
        guard length == literal.utf8CodeUnitCount else { return false }
        return memcmp(base + start, literal.utf8Start, length) == 0
    }

    @inline(__always)
    private nonisolated static func hasASCIIPrefix(
        _ base: UnsafePointer<UInt8>,
        _ length: Int,
        _ lowerLiteral: StaticString
    ) -> Bool {
        let pLen = lowerLiteral.utf8CodeUnitCount
        guard length >= pLen else { return false }
        let pPtr = lowerLiteral.utf8Start
        for i in 0..<pLen {
            if asciiLower(base[i]) != pPtr[i] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private nonisolated static func makeString(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: base + start, count: end - start), as: UTF8.self)
    }

    @inline(__always)
    private nonisolated static func parseUInt64(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> UInt64? {
        guard start < end else { return nil }
        var acc: UInt64 = 0
        for i in start..<end {
            let d = base[i] &- 0x30
            guard d <= 9 else { return nil }
            let (mul, ov1) = acc.multipliedReportingOverflow(by: 10)
            let (sum, ov2) = mul.addingReportingOverflow(UInt64(d))
            if ov1 || ov2 { return nil }
            acc = sum
        }
        return acc
    }

    @inline(__always)
    private nonisolated static func nextUInt64(_ base: UnsafePointer<UInt8>, cursor: inout Int, end: Int) -> UInt64? {
        let s = skipWS(base, from: cursor, end: end)
        guard s < end else {
            cursor = end
            return nil
        }
        let e = scanTokenEnd(base, from: s, end: end)
        cursor = e
        return parseUInt64(base, start: s, end: e)
    }

    @inline(__always)
    private nonisolated static func parseInt64(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> Int64? {
        guard start < end else { return nil }
        var i = start
        var negative = false
        if base[i] == 0x2D {
            negative = true
            i &+= 1
        } else if base[i] == 0x2B {
            i &+= 1
        }
        guard i < end, let mag = parseUInt64(base, start: i, end: end) else { return nil }
        if negative {
            guard mag <= UInt64(Int64.max) &+ 1 else { return nil }
            return mag == UInt64(Int64.max) &+ 1 ? Int64.min : -Int64(mag)
        }
        guard mag <= UInt64(Int64.max) else { return nil }
        return Int64(mag)
    }

    @inline(__always)
    private nonisolated static func parseInt(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> Int? {
        parseInt64(base, start: start, end: end).flatMap { Int(exactly: $0) }
    }

    @inline(__always)
    private nonisolated static func nextInt(_ base: UnsafePointer<UInt8>, cursor: inout Int, end: Int) -> Int? {
        let s = skipWS(base, from: cursor, end: end)
        guard s < end else {
            cursor = end
            return nil
        }
        let e = scanTokenEnd(base, from: s, end: end)
        cursor = e
        return parseInt(base, start: s, end: e)
    }

    /// Exact IEEE-754 powers of 10 (0...15) for bit-accurate single-division decimal conversion.
    private nonisolated static let pow10Table: (
        Double, Double, Double, Double, Double, Double, Double, Double,
        Double, Double, Double, Double, Double, Double, Double, Double
    ) = (
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7,
        1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
    )

    @inline(__always)
    private nonisolated static func pow10(_ exp: Int) -> Double {
        switch exp {
        case 0: return pow10Table.0
        case 1: return pow10Table.1
        case 2: return pow10Table.2
        case 3: return pow10Table.3
        case 4: return pow10Table.4
        case 5: return pow10Table.5
        case 6: return pow10Table.6
        case 7: return pow10Table.7
        case 8: return pow10Table.8
        case 9: return pow10Table.9
        case 10: return pow10Table.10
        case 11: return pow10Table.11
        case 12: return pow10Table.12
        case 13: return pow10Table.13
        case 14: return pow10Table.14
        case 15: return pow10Table.15
        default: return pow(10.0, Double(exp))
        }
    }

    /// Fast IEEE-754 exact ASCII decimal `Double` parser for `/proc` numbers (`12.34`, `0.44`, `864000.42`).
    @inline(__always)
    private nonisolated static func parseDouble(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> Double? {
        guard start < end else { return nil }
        var i = start
        var negative = false
        if base[i] == 0x2D {
            negative = true
            i &+= 1
        } else if base[i] == 0x2B {
            i &+= 1
        }
        guard i < end else { return nil }

        var mantissa: UInt64 = 0
        var totalDigits = 0
        var fracDigits = 0
        var seenDot = false

        while i < end {
            let b = base[i]
            let d = b &- 0x30
            if d <= 9 {
                totalDigits &+= 1
                if totalDigits > 15 {
                    return Double(makeString(base, start: start, end: end))
                }
                mantissa = mantissa &* 10 &+ UInt64(d)
                if seenDot {
                    fracDigits &+= 1
                }
                i &+= 1
            } else if b == 0x2E && !seenDot {
                seenDot = true
                i &+= 1
            } else if b == 0x65 || b == 0x45 {
                return Double(makeString(base, start: start, end: end))
            } else {
                return nil
            }
        }

        guard totalDigits > 0 else { return nil }
        let value = fracDigits == 0 ? Double(mantissa) : (Double(mantissa) / pow10(fracDigits))
        return negative ? -value : value
    }

    @inline(__always)
    private nonisolated static func nextDouble(_ base: UnsafePointer<UInt8>, cursor: inout Int, end: Int) -> Double? {
        let s = skipWS(base, from: cursor, end: end)
        guard s < end else {
            cursor = end
            return nil
        }
        let e = scanTokenEnd(base, from: s, end: end)
        cursor = e
        return parseDouble(base, start: s, end: e)
    }

    @inline(__always)
    private nonisolated static func safeDelta(_ current: UInt64, _ previous: UInt64) -> UInt64 {
        current >= previous ? (current - previous) : 0
    }

    @inline(__always)
    private nonisolated static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(100.0, max(0.0, value))
    }

    // MARK: - Container Parsing Helpers

    private nonisolated static func normalizeContainerID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.count > 12 {
            return String(trimmed.prefix(12))
        }
        return trimmed
    }

    private nonisolated static func normalizeContainerName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("["), name.hasSuffix("]"), name.count >= 2 {
            name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if name.hasPrefix("/") {
            name = String(name.dropFirst())
        }
        return name
    }

    private nonisolated static func parseContainerLine(
        _ line: String,
        runtime: inout ContainerRuntimeKind?,
        statusRaw: inout String?,
        errorDetail: inout String?,
        entries: inout [ContainerEntry],
        seenIDs: inout Set<String>
    ) {
        if line.hasPrefix("RUNTIME=") {
            let value = String(line.dropFirst("RUNTIME=".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            runtime = ContainerRuntimeKind(rawValue: value)
            return
        }
        if line.hasPrefix("STATUS=") {
            statusRaw = String(line.dropFirst("STATUS=".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return
        }
        if line.hasPrefix("ERR=") {
            let msg = String(line.dropFirst("ERR=".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !msg.isEmpty {
                errorDetail = msg
            }
            return
        }

        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count >= 4 else { return }

        let id = normalizeContainerID(String(columns[0]))
        guard !id.isEmpty, seenIDs.insert(id).inserted else { return }

        let rawName = normalizeContainerName(String(columns[1]))
        let name = rawName.isEmpty ? id : rawName
        let image = String(columns[2]).trimmingCharacters(in: .whitespacesAndNewlines)
        let state = ContainerState(rawState: String(columns[3]))
        let statusText = columns.count >= 5
            ? String(columns[4]).trimmingCharacters(in: .whitespacesAndNewlines)
            : state.label
        let ports = columns.count >= 6
            ? String(columns[5]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        entries.append(
            ContainerEntry(
                id: id,
                name: name,
                image: image,
                state: state,
                statusText: statusText,
                ports: ports
            )
        )
    }

    private nonisolated static func parseContainerStatsLine(
        _ line: String,
        into map: inout [String: ContainerResourceSample]
    ) {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count >= 3 else { return }

        let id = normalizeContainerID(String(columns[0]))
        guard !id.isEmpty else { return }

        let cpuPercent = parsePercentToken(String(columns[1]))
        let (memUsed, memLimit) = parseMemoryUsagePair(String(columns[2]))
        let memPercent: Double?
        if columns.count >= 4, let explicitPct = parsePercentToken(String(columns[3])) {
            memPercent = explicitPct
        } else if let used = memUsed, let limit = memLimit, limit > 0 {
            memPercent = (Double(used) / Double(limit)) * 100.0
        } else {
            memPercent = nil
        }

        map[id] = ContainerResourceSample(
            cpuPercent: cpuPercent,
            memoryUsedBytes: memUsed,
            memoryLimitBytes: memLimit,
            memoryPercent: memPercent
        )
    }

    private nonisolated static func parsePercentToken(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != "--", cleaned.lowercased() != "n/a" else {
            return nil
        }
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return max(0, value)
    }

    private nonisolated static func parseMemoryUsagePair(_ raw: String) -> (UInt64?, UInt64?) {
        let parts = raw.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let used = parts.first.flatMap { parseHumanByteSize(String($0)) }
        let limit = parts.count > 1 ? parseHumanByteSize(String(parts[1])) : nil
        return (used, limit)
    }

    public nonisolated static func parseHumanByteSize(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "--", trimmed.lowercased() != "n/a" else {
            return nil
        }

        var numEnd = trimmed.startIndex
        while numEnd < trimmed.endIndex {
            let ch = trimmed[numEnd]
            if ch.isNumber || ch == "." {
                numEnd = trimmed.index(after: numEnd)
            } else {
                break
            }
        }
        guard numEnd > trimmed.startIndex,
              let value = Double(trimmed[..<numEnd]),
              value.isFinite,
              value >= 0 else {
            return nil
        }

        let unit = trimmed[numEnd...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let multiplier: Double
        switch unit {
        case "", "b":
            multiplier = 1
        case "kib":
            multiplier = 1024
        case "mib":
            multiplier = 1024 * 1024
        case "gib":
            multiplier = 1024 * 1024 * 1024
        case "tib":
            multiplier = 1024 * 1024 * 1024 * 1024
        case "kb":
            multiplier = 1_000
        case "mb":
            multiplier = 1_000_000
        case "gb":
            multiplier = 1_000_000_000
        case "tb":
            multiplier = 1_000_000_000_000
        default:
            return nil
        }

        let bytes = value * multiplier
        guard bytes.isFinite, bytes <= Double(UInt64.max) else { return nil }
        return UInt64(bytes.rounded())
    }

    private nonisolated static func classifyContainerError(_ rawError: String) -> ContainerStatusAvailability {
        let lower = rawError.lowercased()
        if lower.contains("permission denied") || lower.contains("access denied") {
            return .permissionDenied
        }
        if lower.contains("cannot connect to the docker daemon")
            || lower.contains("is the docker daemon running")
            || lower.contains("connection refused")
            || lower.contains("no such file or directory")
            || lower.contains("unable to connect to podman") {
            return .daemonStopped
        }
        return .error
    }

    private nonisolated static func mergeContainerStats(
        summary: ContainerSummary,
        statsByID: [String: ContainerResourceSample]
    ) -> ContainerSummary {
        guard summary.availability == .ok, !summary.containers.isEmpty, !statsByID.isEmpty else {
            return summary
        }
        var merged = summary
        merged.containers = summary.containers.map { container in
            guard container.state.isRunning || container.state == .paused,
                  let sample = statsByID[container.id] else {
                return container
            }
            var updated = container
            updated.cpuPercent = sample.cpuPercent
            updated.memoryUsedBytes = sample.memoryUsedBytes
            updated.memoryLimitBytes = sample.memoryLimitBytes
            updated.memoryPercent = sample.memoryPercent
            return updated
        }
        return merged
    }

    // MARK: - GPU Parsing & Stateful Delta Resolution

    private nonisolated static func normalizePCISlot(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // nvidia-smi outputs 8-hex domain e.g. "00000000:01:00.0" -> normalize to "0000:01:00.0"
        if trimmed.count == 16, trimmed.hasPrefix("0000"), trimmed[trimmed.index(trimmed.startIndex, offsetBy: 8)] == ":" {
            return String(trimmed.dropFirst(4))
        }
        return trimmed
    }

    private nonisolated static func parseOptionalDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned != "--",
              cleaned.lowercased() != "n/a",
              !cleaned.hasPrefix("[") else {
            return nil
        }
        guard let v = Double(cleaned), v.isFinite else { return nil }
        return v
    }

    private nonisolated static func parseOptionalUInt64(_ raw: String) -> UInt64? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let u = UInt64(cleaned) { return u }
        if let d = Double(cleaned), d.isFinite, d >= 0, d <= Double(UInt64.max) {
            return UInt64(d.rounded())
        }
        return nil
    }

    private nonisolated static func parseGpuLine(
        _ line: String,
        timeMs: inout Int64?,
        devs: inout [RawGpuDev],
        seenSlots: inout Set<String>,
        intelSysfs: inout [String: RawIntelSysfs],
        igtHeaders: inout [String: String],
        igtRows: inout [String: String],
        fdinfoRows: inout [RawFdinfoRow],
        amdSysfs: inout [String: RawAmdSysfs],
        nvidiaRows: inout [RawNvidiaRow],
        darwinRows: inout [RawDarwinGpuRow]
    ) {
        if line.hasPrefix("TIME_MS=") {
            let val = String(line.dropFirst("TIME_MS=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            timeMs = Int64(val)
            return
        }

        let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard !cols.isEmpty else { return }
        let kind = cols[0]
        func col(_ idx: Int) -> String {
            idx < cols.count ? String(cols[idx]) : ""
        }

        switch kind {
        case "DEV":
            guard cols.count >= 4 else { return }
            let slot = normalizePCISlot(col(1))
            guard !slot.isEmpty, seenSlots.insert(slot).inserted else { return }
            let cardName = col(2).trimmingCharacters(in: .whitespacesAndNewlines)
            let vendorHex = col(3).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let deviceHex = col(4).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let driver = col(5).trimmingCharacters(in: .whitespacesAndNewlines)
            let vfCount = Int(col(6).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let rawName = col(7).trimmingCharacters(in: .whitespacesAndNewlines)
            devs.append(RawGpuDev(
                slot: slot,
                cardName: cardName,
                vendorHex: vendorHex,
                deviceHex: deviceHex,
                driver: driver,
                sriovVFCount: vfCount,
                rawName: rawName
            ))

        case "INTEL_SYSFS":
            guard cols.count >= 2 else { return }
            let slot = normalizePCISlot(col(1))
            guard !slot.isEmpty else { return }
            intelSysfs[slot] = RawIntelSysfs(
                actFreqMHz: parseOptionalDouble(col(2)),
                curFreqMHz: parseOptionalDouble(col(3)),
                maxFreqMHz: parseOptionalDouble(col(4)),
                rc6ResidencyMs: parseOptionalUInt64(col(5)),
                tempMilliC: parseOptionalDouble(col(6)),
                powerMicroW: parseOptionalDouble(col(7))
            )

        case "IGT_HDR":
            guard cols.count >= 3 else { return }
            let slot = normalizePCISlot(col(1))
            let hdr = cols[2...].joined(separator: "\t").trimmingCharacters(in: .whitespacesAndNewlines)
            if !slot.isEmpty && !hdr.isEmpty {
                igtHeaders[slot] = hdr
            }

        case "IGT_ROW":
            guard cols.count >= 3 else { return }
            let slot = normalizePCISlot(col(1))
            let row = cols[2...].joined(separator: "\t").trimmingCharacters(in: .whitespacesAndNewlines)
            if !slot.isEmpty && !row.isEmpty {
                igtRows[slot] = row
            }

        case "FDINFO":
            guard cols.count >= 4 else { return }
            let slot = normalizePCISlot(col(1))
            let clientID = col(2).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slot.isEmpty, !clientID.isEmpty else { return }
            fdinfoRows.append(RawFdinfoRow(
                slot: slot,
                clientID: clientID,
                renderNs: parseOptionalUInt64(col(3)) ?? 0,
                videoNs: parseOptionalUInt64(col(4)) ?? 0,
                vecsNs: parseOptionalUInt64(col(5)) ?? 0,
                copyNs: parseOptionalUInt64(col(6)) ?? 0,
                computeNs: parseOptionalUInt64(col(7)) ?? 0,
                residentBytes: parseOptionalUInt64(col(8)) ?? 0
            ))

        case "AMD_SYSFS":
            guard cols.count >= 2 else { return }
            let slot = normalizePCISlot(col(1))
            guard !slot.isEmpty else { return }
            amdSysfs[slot] = RawAmdSysfs(
                busyPercent: parseOptionalDouble(col(2)),
                vramUsed: parseOptionalUInt64(col(3)),
                vramTotal: parseOptionalUInt64(col(4)),
                gttUsed: parseOptionalUInt64(col(5)),
                gttTotal: parseOptionalUInt64(col(6)),
                tempMilliC: parseOptionalDouble(col(7)),
                powerMicroW: parseOptionalDouble(col(8)),
                sclkMHz: parseOptionalDouble(col(9))
            )

        case "NVIDIA":
            guard cols.count >= 4 else { return }
            nvidiaRows.append(RawNvidiaRow(
                index: col(1).trimmingCharacters(in: .whitespacesAndNewlines),
                busID: normalizePCISlot(col(2)),
                name: col(3).trimmingCharacters(in: .whitespacesAndNewlines),
                gpuUtilPercent: parseOptionalDouble(col(4)),
                memUsedMiB: parseOptionalDouble(col(5)),
                memTotalMiB: parseOptionalDouble(col(6)),
                tempC: parseOptionalDouble(col(7)),
                powerW: parseOptionalDouble(col(8)),
                clockMHz: parseOptionalDouble(col(9)),
                maxClockMHz: parseOptionalDouble(col(10))
            ))

        case "DARWIN_GPU":
            guard cols.count >= 3 else { return }
            let idx = Int(col(1).trimmingCharacters(in: .whitespacesAndNewlines)) ?? darwinRows.count
            darwinRows.append(RawDarwinGpuRow(
                index: idx,
                model: col(2).trimmingCharacters(in: .whitespacesAndNewlines),
                deviceUtilPercent: parseOptionalDouble(col(3)),
                rendererUtilPercent: parseOptionalDouble(col(4)),
                tilerUtilPercent: parseOptionalDouble(col(5)),
                inUseSysMemBytes: parseOptionalUInt64(col(6)),
                allocSysMemBytes: parseOptionalUInt64(col(7)),
                vramUsedBytes: parseOptionalUInt64(col(8)),
                vramFreeBytes: parseOptionalUInt64(col(9)),
                coreClockMHz: parseOptionalDouble(col(10))
            ))

        default:
            break
        }
    }

    private func resolveGPUMetrics(
        gpuTimeMs: Int64?,
        fallbackDtSeconds: Double,
        devs: [RawGpuDev],
        intelSysfs: [String: RawIntelSysfs],
        igtHeaders: [String: String],
        igtRows: [String: String],
        fdinfoRows: [RawFdinfoRow],
        amdSysfs: [String: RawAmdSysfs],
        nvidiaRows: [RawNvidiaRow],
        darwinRows: [RawDarwinGpuRow]
    ) -> GPUSummary {
        let gpuDtMs: Double
        if let curr = gpuTimeMs, let prev = previousGpuTimeMs, curr > prev {
            gpuDtMs = Double(curr - prev)
        } else if fallbackDtSeconds > 0 {
            gpuDtMs = fallbackDtSeconds * 1000.0
        } else {
            gpuDtMs = 0
        }
        if let curr = gpuTimeMs {
            previousGpuTimeMs = curr
        }

        // Compute per-slot DRM fdinfo deltas across active clients
        var nextFdinfoState: [String: DrmFdinfoSample] = [:]
        var fdinfoStatsBySlot: [String: (render: Double, video: Double, vecs: Double, copy: Double, compute: Double, memBytes: UInt64, matchedPrev: Bool, clientCount: Int)] = [:]

        for row in fdinfoRows {
            let key = "\(row.slot)|\(row.clientID)"
            let currSample = DrmFdinfoSample(
                renderNs: row.renderNs,
                videoNs: row.videoNs,
                vecsNs: row.vecsNs,
                copyNs: row.copyNs,
                computeNs: row.computeNs
            )
            nextFdinfoState[key] = currSample

            var acc = fdinfoStatsBySlot[row.slot] ?? (0, 0, 0, 0, 0, 0, false, 0)
            acc.memBytes &+= row.residentBytes
            acc.clientCount += 1

            if let prev = previousDrmFdinfo[key], gpuDtMs > 0 {
                let denomNs = gpuDtMs * 1_000_000.0
                acc.render += Double(Self.safeDelta(row.renderNs, prev.renderNs)) / denomNs * 100.0
                acc.video += Double(Self.safeDelta(row.videoNs, prev.videoNs)) / denomNs * 100.0
                acc.vecs += Double(Self.safeDelta(row.vecsNs, prev.vecsNs)) / denomNs * 100.0
                acc.copy += Double(Self.safeDelta(row.copyNs, prev.copyNs)) / denomNs * 100.0
                acc.compute += Double(Self.safeDelta(row.computeNs, prev.computeNs)) / denomNs * 100.0
                acc.matchedPrev = true
            }
            fdinfoStatsBySlot[row.slot] = acc
        }
        previousDrmFdinfo = nextFdinfoState

        // Map NVIDIA rows by normalized PCI bus ID to deduplicate against DRM cards
        var nvidiaBySlot: [String: RawNvidiaRow] = [:]
        for nv in nvidiaRows where !nv.busID.isEmpty {
            nvidiaBySlot[nv.busID] = nv
        }

        var devices: [GPUDeviceMetrics] = []
        var consumedNvidiaSlots: Set<String> = []

        for dev in devs {
            let vendor = Self.vendorFromHex(dev.vendorHex)

            // If NVIDIA DRM card also has nvidia-smi data, emit the richer nvidia-smi device
            if vendor == .nvidia, let nv = nvidiaBySlot[dev.slot] {
                consumedNvidiaSlots.insert(dev.slot)
                devices.append(Self.buildNvidiaDevice(nv, cardName: dev.cardName))
                continue
            }

            let displayName = Self.normalizeGPUDisplayName(
                rawName: dev.rawName,
                vendor: vendor,
                driver: dev.driver,
                deviceHex: dev.deviceHex
            )

            switch vendor {
            case .intel:
                let sys = intelSysfs[dev.slot]
                let kind = Self.classifyIntelKind(name: displayName, rawName: dev.rawName, slot: dev.slot)
                let igtSample: (engines: [GPUEngineMetric], maxUtil: Double?, actFreq: Double?, powerW: Double?)?
                if let hdr = igtHeaders[dev.slot], let row = igtRows[dev.slot] {
                    igtSample = Self.parseIntelGpuTopCSV(header: hdr, row: row)
                } else {
                    igtSample = nil
                }

                // Compute optional rc6 hardware residency delta
                var rc6BusyPct: Double? = nil
                if let currRc6 = sys?.rc6ResidencyMs {
                    if let prevRc6 = previousIntelRc6Ms[dev.slot], gpuDtMs > 0 {
                        let dRc6 = Double(Self.safeDelta(currRc6, prevRc6))
                        let idlePct = min(100.0, max(0.0, (dRc6 / gpuDtMs) * 100.0))
                        var busy = Self.clampPercent(100.0 - idlePct)
                        if (sys?.actFreqMHz ?? 0) == 0 && busy < 2.0 {
                            busy = 0
                        }
                        rc6BusyPct = busy
                    }
                    previousIntelRc6Ms[dev.slot] = currRc6
                }

                let fdStats = fdinfoStatsBySlot[dev.slot]
                let fdEngines: [GPUEngineMetric] = {
                    guard let s = fdStats else { return [] }
                    var list: [GPUEngineMetric] = [
                        GPUEngineMetric(id: "rcs", name: "3D / Render", utilizationPercent: Self.clampPercent(s.render)),
                        GPUEngineMetric(id: "vcs", name: "视频编解码", utilizationPercent: Self.clampPercent(s.video))
                    ]
                    if s.vecs >= 0.1 {
                        list.append(GPUEngineMetric(id: "vecs", name: "视频增强", utilizationPercent: Self.clampPercent(s.vecs)))
                    }
                    if s.copy >= 0.1 {
                        list.append(GPUEngineMetric(id: "bcs", name: "拷贝", utilizationPercent: Self.clampPercent(s.copy)))
                    }
                    if s.compute >= 0.1 {
                        list.append(GPUEngineMetric(id: "ccs", name: "计算", utilizationPercent: Self.clampPercent(s.compute)))
                    }
                    return list
                }()
                let fdMaxUtil: Double? = fdStats.map { s in
                    Self.clampPercent(max(s.render, max(s.video, max(s.vecs, max(s.copy, s.compute)))))
                }

                let finalUtil: Double?
                let finalEngines: [GPUEngineMetric]
                let source: GPUTelemetrySource
                let note: String?

                if let igt = igtSample, let util = igt.maxUtil {
                    // Best: intel_gpu_top PMU (global across host + SR-IOV VMs)
                    finalUtil = util
                    finalEngines = igt.engines
                    source = .intelGpuTop
                    note = nil
                } else if let fd = fdStats, fd.matchedPrev, let util = fdMaxUtil, (util >= 0.5 || rc6BusyPct == nil) {
                    // Tool-free Linux 5.19+ DRM fdinfo per-engine utilization
                    finalUtil = util
                    finalEngines = fdEngines
                    source = .drmFdinfo
                    note = nil
                } else if let rc6Busy = rc6BusyPct {
                    // Tool-free bare-metal hardware GT active % via rc6_residency_ms
                    finalUtil = rc6Busy
                    finalEngines = fdEngines
                    source = .intelRc6
                    note = nil
                } else if sys?.rc6ResidencyMs == nil && sys?.actFreqMHz == nil {
                    // Guest VM (e.g. SR-IOV VF): DRM fdinfo reports 0% when idle or no user-owned DRM processes
                    finalUtil = fdMaxUtil ?? 0.0
                    finalEngines = fdEngines
                    source = .drmFdinfo
                    note = fdStats == nil ? "空闲（DRM fdinfo）" : nil
                } else {
                    finalUtil = fdMaxUtil
                    finalEngines = fdEngines
                    source = .freqOnly
                    note = nil
                }

                let actFreq = igtSample?.actFreq ?? sys?.actFreqMHz
                let maxFreq = sys?.maxFreqMHz ?? sys?.curFreqMHz
                let powerW = igtSample?.powerW ?? sys?.powerMicroW.map { $0 / 1_000_000.0 }
                let tempC = sys?.tempMilliC.map { $0 / 1000.0 }
                let memUsed = (fdStats?.memBytes ?? 0) > 0 ? fdStats?.memBytes : nil

                devices.append(GPUDeviceMetrics(
                    id: dev.slot,
                    cardName: dev.cardName.isEmpty ? nil : dev.cardName,
                    name: displayName,
                    vendor: .intel,
                    kind: kind,
                    driver: dev.driver.isEmpty ? nil : dev.driver,
                    sriovVFCount: dev.sriovVFCount > 0 ? dev.sriovVFCount : nil,
                    utilizationPercent: finalUtil,
                    engines: finalEngines,
                    memoryUsedBytes: memUsed,
                    memoryTotalBytes: nil,
                    memoryIsShared: kind == .integrated,
                    temperatureCelsius: tempC,
                    powerWatts: powerW,
                    clockMHz: actFreq,
                    maxClockMHz: maxFreq,
                    telemetrySource: source,
                    telemetryNote: note
                ))

            case .amd:
                let amd = amdSysfs[dev.slot]
                let kind = Self.classifyAmdKind(
                    name: displayName,
                    rawName: dev.rawName,
                    vramTotal: amd?.vramTotal,
                    gttTotal: amd?.gttTotal
                )
                let useGttFallback = (kind == .integrated) && (amd?.vramTotal ?? 0) == 0 && (amd?.gttTotal ?? 0) > 0
                let memUsed = useGttFallback ? amd?.gttUsed : amd?.vramUsed
                let memTotal = useGttFallback ? amd?.gttTotal : amd?.vramTotal

                devices.append(GPUDeviceMetrics(
                    id: dev.slot,
                    cardName: dev.cardName.isEmpty ? nil : dev.cardName,
                    name: displayName,
                    vendor: .amd,
                    kind: kind,
                    driver: dev.driver.isEmpty ? nil : dev.driver,
                    sriovVFCount: dev.sriovVFCount > 0 ? dev.sriovVFCount : nil,
                    utilizationPercent: amd?.busyPercent.map { Self.clampPercent($0) },
                    engines: [],
                    memoryUsedBytes: memUsed,
                    memoryTotalBytes: memTotal,
                    memoryIsShared: useGttFallback,
                    temperatureCelsius: amd?.tempMilliC.map { $0 / 1000.0 },
                    powerWatts: amd?.powerMicroW.map { $0 / 1_000_000.0 },
                    clockMHz: amd?.sclkMHz,
                    maxClockMHz: nil,
                    telemetrySource: .amdSysfs
                ))

            case .nvidia, .apple, .other:
                // NVIDIA without nvidia-smi (e.g. nouveau) or other real DRM device
                devices.append(GPUDeviceMetrics(
                    id: dev.slot,
                    cardName: dev.cardName.isEmpty ? nil : dev.cardName,
                    name: displayName,
                    vendor: vendor,
                    kind: vendor == .nvidia ? .discrete : .unknown,
                    driver: dev.driver.isEmpty ? nil : dev.driver,
                    telemetrySource: .freqOnly
                ))
            }
        }

        // Append any NVIDIA GPUs reported by nvidia-smi that were not matched to a DRM card
        for nv in nvidiaRows {
            let slot = nv.busID.isEmpty ? "nvidia-\(nv.index)" : nv.busID
            if consumedNvidiaSlots.contains(slot) { continue }
            devices.append(Self.buildNvidiaDevice(nv, cardName: nil))
        }

        // Append any macOS IOAccelerator GPUs reported by remote Darwin collector
        for darwin in darwinRows {
            devices.append(Self.buildDarwinGPUDevice(darwin))
        }

        return GPUSummary(devices: devices)
    }

    private nonisolated static func buildDarwinGPUDevice(_ row: RawDarwinGpuRow) -> GPUDeviceMetrics {
        let name = row.model.isEmpty ? "macOS GPU" : row.model
        let lowerName = name.lowercased()
        let vendor: GPUVendor = if lowerName.contains("apple") {
            .apple
        } else if lowerName.contains("intel") {
            .intel
        } else if lowerName.contains("amd") || lowerName.contains("radeon") {
            .amd
        } else if lowerName.contains("nvidia") {
            .nvidia
        } else {
            .other
        }

        let kind: GPUKind = (vendor == .apple || vendor == .intel) ? .integrated : .discrete
        var engines: [GPUEngineMetric] = []
        if let r = row.rendererUtilPercent {
            engines.append(GPUEngineMetric(id: "rcs", name: "3D / 渲染", utilizationPercent: clampPercent(r)))
        }
        if let t = row.tilerUtilPercent {
            engines.append(GPUEngineMetric(id: "ccs", name: "Tiler / 几何", utilizationPercent: clampPercent(t)))
        }

        let effectiveUtil = row.deviceUtilPercent ?? engines.map(\.utilizationPercent).max()
        let isUnified = (vendor == .apple || vendor == .intel)
        let memUsed = row.inUseSysMemBytes ?? row.vramUsedBytes
        let discreteTotal: UInt64? = isUnified
            ? nil
            : row.vramFreeBytes.flatMap { free in memUsed.map { $0 &+ free } }

        return GPUDeviceMetrics(
            id: "iokit-gpu-\(row.index)",
            cardName: "gpu\(row.index)",
            name: name,
            vendor: vendor,
            kind: kind,
            driver: vendor == .apple ? "AGXMetal" : "IOAccelerator",
            sriovVFCount: nil,
            utilizationPercent: effectiveUtil.map { clampPercent($0) },
            engines: engines,
            memoryUsedBytes: memUsed,
            memoryTotalBytes: discreteTotal,
            memoryIsShared: isUnified,
            temperatureCelsius: nil,
            powerWatts: nil,
            clockMHz: row.coreClockMHz,
            maxClockMHz: nil,
            telemetrySource: .iokit,
            telemetryNote: vendor == .apple ? "Apple 统一内存架构" : nil
        )
    }

    private nonisolated static func buildNvidiaDevice(_ nv: RawNvidiaRow, cardName: String?) -> GPUDeviceMetrics {
        let id = nv.busID.isEmpty ? "nvidia-\(nv.index)" : nv.busID
        let memUsed = nv.memUsedMiB.map { UInt64(max(0, $0) * 1024.0 * 1024.0) }
        let memTotal = nv.memTotalMiB.map { UInt64(max(0, $0) * 1024.0 * 1024.0) }
        let name = nv.name.isEmpty ? "NVIDIA GPU #\(nv.index)" : nv.name
        return GPUDeviceMetrics(
            id: id,
            cardName: cardName,
            name: name,
            vendor: .nvidia,
            kind: .discrete,
            driver: "nvidia",
            utilizationPercent: nv.gpuUtilPercent.map { clampPercent($0) },
            engines: [],
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal,
            memoryIsShared: false,
            temperatureCelsius: nv.tempC,
            powerWatts: nv.powerW,
            clockMHz: nv.clockMHz,
            maxClockMHz: nv.maxClockMHz,
            telemetrySource: .nvidiaSmi
        )
    }

    private nonisolated static func vendorFromHex(_ hex: String) -> GPUVendor {
        switch hex.lowercased() {
        case "0x8086": return .intel
        case "0x1002": return .amd
        case "0x10de": return .nvidia
        default: return .other
        }
    }

    private nonisolated static func normalizeGPUDisplayName(
        rawName: String,
        vendor: GPUVendor,
        driver: String,
        deviceHex: String
    ) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let suffix = driver.isEmpty ? deviceHex : (deviceHex.isEmpty ? driver : "\(driver) · \(deviceHex)")
            return suffix.isEmpty ? "\(vendor.displayName) GPU" : "\(vendor.displayName) GPU (\(suffix))"
        }

        // Strip trailing "(rev xx)"
        var cleaned = trimmed
        if let revRange = cleaned.range(of: " (rev ", options: .backwards) {
            cleaned = String(cleaned[..<revRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Prefer concise bracketed marketing name when present (e.g. "Intel Corporation Alder Lake-S GT1 [UHD Graphics 730]")
        if let open = cleaned.lastIndex(of: "["),
           let close = cleaned.lastIndex(of: "]"),
           open < close {
            let inner = String(cleaned[cleaned.index(after: open)..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty,
               inner.lowercased() != "amd/ati",
               !inner.contains(":") {
                let prefix = vendor == .other ? "" : "\(vendor.displayName) "
                if inner.lowercased().hasPrefix(vendor.displayName.lowercased()) {
                    return inner
                }
                return "\(prefix)\(inner)"
            }
        }

        cleaned = cleaned
            .replacingOccurrences(of: "Intel Corporation ", with: "Intel ")
            .replacingOccurrences(of: "Advanced Micro Devices, Inc. [AMD/ATI] ", with: "AMD ")
            .replacingOccurrences(of: "NVIDIA Corporation ", with: "NVIDIA ")
        return cleaned
    }

    private nonisolated static func classifyIntelKind(name: String, rawName: String, slot: String) -> GPUKind {
        let combined = (name + " " + rawName).lowercased()
        let discreteKeywords = ["arc a", "arc b", "flex ", "data center gpu", "dg1", "dg2", "battlemage", "alchemist"]
        if discreteKeywords.contains(where: { combined.contains($0) }) {
            return .discrete
        }
        return .integrated
    }

    private nonisolated static func classifyAmdKind(
        name: String,
        rawName: String,
        vramTotal: UInt64?,
        gttTotal: UInt64?
    ) -> GPUKind {
        let combined = (name + " " + rawName).lowercased()
        let discreteKeywords = ["radeon rx", "radeon pro", "instinct", "firepro", "navi "]
        if discreteKeywords.contains(where: { combined.contains($0) }) {
            return .discrete
        }
        let integratedKeywords = ["apu", "phoenix", "renoir", "cezanne", "raphael", "rembrandt", "barcelo", "picasso", "lucienne", "strix", "hawk point", "granite ridge", "mendocino", "vangogh"]
        if integratedKeywords.contains(where: { combined.contains($0) }) {
            return .integrated
        }
        if combined.contains("radeon graphics") {
            return .integrated
        }
        if let vram = vramTotal, vram > 0, vram <= 1024 * 1024 * 1024, let gtt = gttTotal, gtt > vram {
            return .integrated
        }
        return .discrete
    }

    private nonisolated static func parseIntelGpuTopCSV(
        header: String,
        row: String
    ) -> (engines: [GPUEngineMetric], maxUtil: Double?, actFreq: Double?, powerW: Double?)? {
        let headers = header.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let values = row.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard headers.count >= 4, values.count >= 4 else { return nil }

        var actFreq: Double?
        var powerW: Double?
        var rc6Pct: Double?
        var rcsPct: Double?
        var vcsPct: Double?
        var vecsPct: Double?
        var bcsPct: Double?
        var ccsPct: Double?

        let limit = min(headers.count, values.count)
        for i in 0..<limit {
            let h = headers[i]
            guard let v = parseOptionalDouble(values[i]) else { continue }
            if h == "freq mhz act" || (h.contains("freq") && h.contains("act")) {
                actFreq = v
            } else if h == "power w gpu" || (h.contains("power") && h.contains("gpu")) {
                powerW = v
            } else if h == "rc6 %" || h.hasPrefix("rc6") {
                rc6Pct = clampPercent(v)
            } else if (h.hasPrefix("rcs") || h.hasPrefix("render/3d")) && h.hasSuffix("%") {
                rcsPct = max(rcsPct ?? 0, clampPercent(v))
            } else if (h.hasPrefix("vcs") || h.hasPrefix("video")) && !h.hasPrefix("vecs") && !h.contains("enhance") && h.hasSuffix("%") {
                vcsPct = max(vcsPct ?? 0, clampPercent(v))
            } else if (h.hasPrefix("vecs") || h.contains("videoenhance")) && h.hasSuffix("%") {
                vecsPct = max(vecsPct ?? 0, clampPercent(v))
            } else if (h.hasPrefix("bcs") || h.hasPrefix("blitter")) && h.hasSuffix("%") {
                bcsPct = max(bcsPct ?? 0, clampPercent(v))
            } else if (h.hasPrefix("ccs") || h.hasPrefix("compute")) && h.hasSuffix("%") {
                ccsPct = max(ccsPct ?? 0, clampPercent(v))
            }
        }

        var engines: [GPUEngineMetric] = []
        if let r = rcsPct {
            engines.append(GPUEngineMetric(id: "rcs", name: "3D / Render", utilizationPercent: r))
        }
        if let v = vcsPct {
            engines.append(GPUEngineMetric(id: "vcs", name: "视频编解码", utilizationPercent: v))
        }
        if let ve = vecsPct, ve >= 0.1 {
            engines.append(GPUEngineMetric(id: "vecs", name: "视频增强", utilizationPercent: ve))
        }
        if let b = bcsPct, b >= 0.1 {
            engines.append(GPUEngineMetric(id: "bcs", name: "拷贝", utilizationPercent: b))
        }
        if let c = ccsPct, c >= 0.1 {
            engines.append(GPUEngineMetric(id: "ccs", name: "计算", utilizationPercent: c))
        }

        let engineMax = engines.map(\.utilizationPercent).max()
        let maxUtil = engineMax ?? rc6Pct.map { clampPercent(100.0 - $0) }
        return (engines: engines, maxUtil: maxUtil, actFreq: actFreq, powerW: powerW)
    }

    // MARK: - Thermal Telemetry Parsing & Curation

    private nonisolated static func parseThermalLine(_ line: String, into rows: inout [RawThermalRow]) {
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let tag = cols.first, !tag.isEmpty else { return }

        switch tag {
        case "HWMON":
            guard cols.count >= 4,
                  let rawVal = parseOptionalTemperatureValue(cols[3]),
                  let celsius = normalizeLinuxTemperature(rawVal) else {
                return
            }
            let critRaw = cols.count >= 5 ? parseOptionalTemperatureValue(cols[4]) : nil
            let critC = critRaw.flatMap { normalizeLinuxTemperature($0) }
            rows.append(RawThermalRow(
                source: .hwmon,
                driver: cols[1],
                label: cols[2],
                celsius: celsius,
                criticalCelsius: critC
            ))

        case "TZ":
            guard cols.count >= 3,
                  let rawVal = parseOptionalTemperatureValue(cols[2]),
                  let celsius = normalizeLinuxTemperature(rawVal) else {
                return
            }
            rows.append(RawThermalRow(
                source: .thermalZone,
                driver: cols[1],
                label: cols[1],
                celsius: celsius,
                criticalCelsius: nil
            ))

        case "DARWIN":
            guard cols.count >= 3,
                  let celsius = parseOptionalTemperatureValue(cols[2]),
                  celsius >= 1.0 && celsius <= 125.0 else {
                return
            }
            rows.append(RawThermalRow(
                source: .darwinTool,
                driver: "darwin",
                label: cols[1],
                celsius: celsius,
                criticalCelsius: nil
            ))

        case "DARWIN_BAT":
            guard cols.count >= 2,
                  let rawVal = parseOptionalTemperatureValue(cols[1]) else {
                return
            }
            // AppleSmartBattery reports centidegrees Celsius (e.g. 3015 = 30.15°C)
            let celsius = rawVal > 200.0 ? (rawVal / 100.0) : rawVal
            guard celsius >= 1.0 && celsius <= 95.0 else { return }
            rows.append(RawThermalRow(
                source: .darwinBattery,
                driver: "battery",
                label: "电池",
                celsius: celsius,
                criticalCelsius: nil
            ))

        default:
            break
        }
    }

    private nonisolated static func parseOptionalTemperatureValue(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Extract leading signed numeric portion (handles "48.2°C", "48.2 C", "48000", etc.)
        var cleaned = ""
        cleaned.reserveCapacity(trimmed.count)
        var started = false
        var hasDot = false
        for ch in trimmed {
            if !started {
                if ch == "-" || ch == "+" || ch.isNumber {
                    started = true
                    cleaned.append(ch)
                }
            } else {
                if ch.isNumber {
                    cleaned.append(ch)
                } else if ch == "." && !hasDot {
                    hasDot = true
                    cleaned.append(ch)
                } else {
                    break
                }
            }
        }
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private nonisolated static func normalizeLinuxTemperature(_ raw: Double) -> Double? {
        let celsius = abs(raw) > 200.0 ? (raw / 1000.0) : raw
        guard celsius.isFinite, celsius >= 1.0, celsius <= 125.0 else { return nil }
        return celsius
    }

    private nonisolated static func resolveThermalMetrics(
        rawRows: [RawThermalRow],
        gpus: GPUSummary
    ) -> ThermalMetrics {
        var cpuPackageTemps: [(name: String, celsius: Double, crit: Double?, priority: Int)] = []
        var cpuCoreTemps: [Double] = []
        var cpuCoreCrit: Double?
        var gpuTemps: [(name: String, celsius: Double, crit: Double?)] = []
        var diskTemps: [(name: String, celsius: Double, crit: Double?)] = []
        var boardTemps: [(name: String, celsius: Double, crit: Double?)] = []
        var batteryTemps: [(name: String, celsius: Double, crit: Double?)] = []
        var otherTemps: [(name: String, celsius: Double, crit: Double?)] = []

        var nvmeSeenCount = 0
        var driveSeenCount = 0
        var hasHwmonCpu = false
        var hasHwmonAcpi = false
        var hasHwmonGpu = false

        // Pass 1: Process hwmon and Darwin tool readings first (highest fidelity)
        for row in rawRows where row.source != .thermalZone {
            let drv = row.driver.lowercased()
            let lab = row.label.lowercased()

            if row.source == .darwinTool {
                if lab == "cpu" {
                    cpuPackageTemps.append(("CPU", row.celsius, nil, 0))
                    hasHwmonCpu = true
                } else if lab == "gpu" {
                    gpuTemps.append(("GPU", row.celsius, nil))
                    hasHwmonGpu = true
                } else {
                    boardTemps.append((row.label.isEmpty ? "系统" : row.label, row.celsius, nil))
                }
                continue
            }
            if row.source == .darwinBattery {
                batteryTemps.append(("电池", row.celsius, nil))
                continue
            }

            // Linux HWMON classification
            if drv == "coretemp" || drv == "k10temp" || drv == "zenpower" || drv == "fam15h_power"
                || drv == "cpu_thermal" || drv == "soc_thermal" || drv == "cputemp" {
                hasHwmonCpu = true
                if lab.hasPrefix("package") || lab.hasPrefix("physical id") || lab == "tdie" {
                    let displayName = row.label.isEmpty ? "CPU 封装" : friendlyCpuLabel(row.label)
                    cpuPackageTemps.append((displayName, row.celsius, row.criticalCelsius, 0))
                } else if lab == "tctl" || lab.hasPrefix("tccd") || lab.isEmpty {
                    let displayName = row.label.isEmpty ? "CPU" : friendlyCpuLabel(row.label)
                    cpuPackageTemps.append((displayName, row.celsius, row.criticalCelsius, 1))
                } else if lab.hasPrefix("core") {
                    cpuCoreTemps.append(row.celsius)
                    if let c = row.criticalCelsius { cpuCoreCrit = cpuCoreCrit.map { min($0, c) } ?? c }
                } else {
                    cpuPackageTemps.append((friendlyCpuLabel(row.label), row.celsius, row.criticalCelsius, 2))
                }
            } else if drv == "amdgpu" || drv == "nouveau" || drv == "radeon" || drv == "i915" || drv == "xe" {
                hasHwmonGpu = true
                // Prefer edge / primary temp over duplicate mem/junction unless it's the only one
                if lab.isEmpty || lab == "edge" || lab == "gpu" || lab == "temp1" {
                    gpuTemps.append(("GPU", row.celsius, row.criticalCelsius))
                } else if lab == "junction" || lab == "hotspot" {
                    gpuTemps.append(("GPU 热点", row.celsius, row.criticalCelsius))
                }
            } else if drv == "nvme" {
                // Prefer Composite; skip secondary Sensor 1/2/3 on same controller to keep UI crisp
                if lab.isEmpty || lab == "composite" {
                    nvmeSeenCount += 1
                    let name = nvmeSeenCount == 1 ? "NVMe SSD" : "NVMe \(nvmeSeenCount)"
                    diskTemps.append((name, row.celsius, row.criticalCelsius))
                }
            } else if drv == "drivetemp" {
                driveSeenCount += 1
                let name = driveSeenCount == 1 ? "硬盘" : "硬盘 \(driveSeenCount)"
                diskTemps.append((name, row.celsius, row.criticalCelsius))
            } else if drv == "acpitz" || drv.hasPrefix("pch_") {
                hasHwmonAcpi = true
                let name = drv.hasPrefix("pch_") ? "芯片组 PCH" : "主板 ACPI"
                boardTemps.append((name, row.celsius, row.criticalCelsius))
            } else if drv.hasPrefix("bat") || drv.contains("battery") {
                batteryTemps.append(("电池", row.celsius, row.criticalCelsius))
            } else if lab.contains("cpu") || lab.contains("peci") || lab.contains("package") || lab.contains("tdie") || lab.contains("tctl") {
                hasHwmonCpu = true
                cpuPackageTemps.append((friendlyCpuLabel(row.label), row.celsius, row.criticalCelsius, 2))
            } else if lab.contains("systin") || lab.contains("motherboard") || lab == "system" || lab == "mb" || lab == "ambient" {
                boardTemps.append((row.label.isEmpty ? "主板" : row.label, row.celsius, row.criticalCelsius))
            } else if drv.hasPrefix("iwlwifi") || drv.hasPrefix("mt79") || drv.hasPrefix("r8169") || drv.hasPrefix("ixgbe") {
                otherTemps.append(("网卡", row.celsius, row.criticalCelsius))
            } else if drv.hasPrefix("spd") || drv.hasPrefix("jc42") {
                otherTemps.append(("内存", row.celsius, row.criticalCelsius))
            } else if !row.label.isEmpty || !row.driver.isEmpty {
                let name = !row.label.isEmpty ? row.label : row.driver
                otherTemps.append((name, row.celsius, row.criticalCelsius))
            }
        }

        // Pass 2: Fallback / supplement from /sys/class/thermal/thermal_zone*
        for row in rawRows where row.source == .thermalZone {
            let t = row.driver.lowercased()
            if t == "x86_pkg_temp" || t.contains("cpu") || t.contains("soc-thermal") || t.contains("soc_thermal") || t == "tcpu" || t == "b0d4" {
                if !hasHwmonCpu {
                    let name = t == "x86_pkg_temp" ? "CPU 封装" : "CPU"
                    cpuPackageTemps.append((name, row.celsius, nil, 1))
                }
            } else if t.contains("gpu") {
                if !hasHwmonGpu {
                    gpuTemps.append(("GPU", row.celsius, nil))
                }
            } else if t == "acpitz" || t.hasPrefix("pch") || t.contains("board") || t.contains("sys") {
                if !hasHwmonAcpi && boardTemps.isEmpty {
                    let name = t.hasPrefix("pch") ? "芯片组 PCH" : "主板 ACPI"
                    boardTemps.append((name, row.celsius, nil))
                }
            } else if t.contains("nvme") || t.contains("ssd") {
                if diskTemps.isEmpty {
                    diskTemps.append(("SSD", row.celsius, nil))
                }
            } else if t.contains("bat") {
                if batteryTemps.isEmpty {
                    batteryTemps.append(("电池", row.celsius, nil))
                }
            } else if cpuPackageTemps.isEmpty && boardTemps.isEmpty && otherTemps.count < 2 {
                otherTemps.append((row.driver, row.celsius, nil))
            }
        }

        // Merge GPU temperatures from GPU telemetry (e.g. nvidia-smi, amdgpu/i915 card hwmon)
        for device in gpus.devices {
            if let t = device.temperatureCelsius, t >= 1.0 && t <= 125.0 {
                if gpuTemps.isEmpty {
                    gpuTemps.append((device.name, t, nil))
                }
            }
        }

        // Resolve headline temperatures
        cpuPackageTemps.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.name < rhs.name
        }

        let cpuCelsius: Double?
        if let topCpu = cpuPackageTemps.first {
            cpuCelsius = topCpu.celsius
        } else if !cpuCoreTemps.isEmpty {
            cpuCelsius = cpuCoreTemps.reduce(0, +) / Double(cpuCoreTemps.count)
        } else {
            cpuCelsius = nil
        }

        let gpuCelsius: Double? = gpuTemps.first?.celsius ?? gpus.devices.compactMap(\.temperatureCelsius).max()
        let systemCelsius: Double? = boardTemps.first?.celsius

        // Build clean deduplicated curated sensor list (capped at 8)
        var sensors: [ThermalSensorReading] = []
        var seenNames: Set<String> = []

        func appendSensor(id: String, name: String, category: ThermalSensorCategory, celsius: Double, crit: Double?) {
            let key = "\(category.rawValue)|\(name.lowercased())"
            guard seenNames.insert(key).inserted else { return }
            sensors.append(ThermalSensorReading(
                id: id,
                name: name,
                category: category,
                celsius: celsius,
                criticalCelsius: crit
            ))
        }

        if !cpuPackageTemps.isEmpty {
            for (idx, item) in cpuPackageTemps.prefix(2).enumerated() {
                appendSensor(id: "cpu-\(idx)", name: item.name, category: .cpu, celsius: item.celsius, crit: item.crit)
            }
        } else if let avgCore = cpuCelsius {
            appendSensor(id: "cpu-cores", name: "CPU 核心", category: .cpu, celsius: avgCore, crit: cpuCoreCrit)
        }

        for (idx, item) in gpuTemps.prefix(2).enumerated() {
            appendSensor(id: "gpu-\(idx)", name: item.name, category: .gpu, celsius: item.celsius, crit: item.crit)
        }

        for (idx, item) in boardTemps.prefix(2).enumerated() {
            appendSensor(id: "board-\(idx)", name: item.name, category: .motherboard, celsius: item.celsius, crit: item.crit)
        }

        for (idx, item) in diskTemps.prefix(3).enumerated() {
            appendSensor(id: "disk-\(idx)", name: item.name, category: .disk, celsius: item.celsius, crit: item.crit)
        }

        for (idx, item) in batteryTemps.prefix(1).enumerated() {
            appendSensor(id: "bat-\(idx)", name: item.name, category: .battery, celsius: item.celsius, crit: item.crit)
        }

        for (idx, item) in otherTemps.prefix(2).enumerated() where sensors.count < 8 {
            appendSensor(id: "other-\(idx)", name: item.name, category: .other, celsius: item.celsius, crit: item.crit)
        }

        sensors.sort { lhs, rhs in
            if lhs.category.sortPriority != rhs.category.sortPriority {
                return lhs.category.sortPriority < rhs.category.sortPriority
            }
            return lhs.id < rhs.id
        }

        return ThermalMetrics(
            cpuCelsius: cpuCelsius,
            gpuCelsius: gpuCelsius,
            systemCelsius: systemCelsius,
            sensors: Array(sensors.prefix(8))
        )
    }

    private nonisolated static func friendlyCpuLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "package id 0" || lower == "physical id 0" {
            return "CPU 封装"
        }
        if lower.hasPrefix("package id ") {
            let suffix = trimmed.dropFirst("package id ".count)
            return "CPU \(suffix) 封装"
        }
        if lower == "tdie" { return "CPU Tdie" }
        if lower == "tctl" { return "CPU Tctl" }
        return trimmed
    }
}

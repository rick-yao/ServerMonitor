import Foundation
import Darwin

/// Errors thrown when a collector frame cannot be parsed at all.
enum MetricsParserError: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case missingSections

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "采集帧内容为空"
        case .missingSections:
            return "采集帧中未包含有效的系统指标分段"
        }
    }
}

/// High-throughput single-pass UTF-8 parser for Debian/Ubuntu Linux `/proc` telemetry frames.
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
actor LinuxMetricsParser: MetricsFrameParsing {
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
        "configfs", "fusectl", "binfmt_misc", "ramfs", "rpc_pipefs", "bpf"
    ]

    init() {
        scratchDiskRows.reserveCapacity(16)
    }

    // MARK: - MetricsFrameParsing

    func resetState() {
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
    }

    // MARK: - One-Shot Static Header Parser

    nonisolated func parseStaticHeader(_ rawText: String, sshTargetHost: String) throws -> StaticSystemInfo {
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

    func parseMetricFrame(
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

        // Network interfaces delta calculation
        var networkInterfaces: [NetworkInterfaceMetrics] = []
        networkInterfaces.reserveCapacity(rawNetRows.count)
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

            previousNetCounters[row.name] = ByteCounterPair(rx: row.rx, tx: row.tx)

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
            containers: resolvedContainers
        )

        let point = snapshot.toTimeSeriesPoint(includeVirtualNetwork: includeVirtualNetwork)
        return ParsedMetricFrame(snapshot: snapshot, point: point)
    }

    // MARK: - Zero-Allocation ASCII Classification Helpers

    nonisolated static func isVirtualInterface(_ name: String) -> Bool {
        var copy = name
        return copy.withUTF8 { buf in
            guard let base = buf.baseAddress, buf.count >= 2 else { return false }
            let n = buf.count
            let c0 = asciiLower(base[0])
            let c1 = asciiLower(base[1])

            switch c0 {
            case 0x6C: // 'l' -> "lo"
                return n == 2 && c1 == 0x6F
            case 0x64: // 'd' -> "docker"
                return hasASCIIPrefix(base, n, "docker")
            case 0x62: // 'b' -> "br-"
                return n >= 3 && c1 == 0x72 && base[2] == 0x2D
            case 0x76: // 'v' -> "veth", "virbr"
                return hasASCIIPrefix(base, n, "veth") || hasASCIIPrefix(base, n, "virbr")
            case 0x63: // 'c' -> "cni", "cali"
                return hasASCIIPrefix(base, n, "cni") || hasASCIIPrefix(base, n, "cali")
            case 0x66: // 'f' -> "flannel"
                return hasASCIIPrefix(base, n, "flannel")
            case 0x74: // 't' -> "tun", "tap", "tailscale"
                return hasASCIIPrefix(base, n, "tun")
                    || hasASCIIPrefix(base, n, "tap")
                    || hasASCIIPrefix(base, n, "tailscale")
            case 0x77: // 'w' -> "wg"
                return c1 == 0x67
            case 0x70: // 'p' -> "podman"
                return hasASCIIPrefix(base, n, "podman")
            case 0x6B: // 'k' -> "kube"
                return hasASCIIPrefix(base, n, "kube")
            default:
                return false
            }
        }
    }

    nonisolated static func isSystemPseudoFilesystem(device: String, filesystem: String) -> Bool {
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
        perCoreFlat: inout ContiguousArray<CpuJiffies?>,
        maxCoreID: inout Int,
        perCoreOverflow: inout [Int: CpuJiffies],
        procsRunning: inout Int?,
        procsBlocked: inout Int?
    ) {
        let tokEnd = scanTokenEnd(base, from: start, end: end)
        let labelLen = tokEnd - start
        guard labelLen >= 3, tokEnd < end else { return }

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
                isSystemPseudo: isSystemPseudoFilesystem(device: device, filesystem: fsType)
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
                isSystemPseudo: isSystemPseudoFilesystem(device: device, filesystem: "unknown")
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
        maxCoreID: Int,
        perCoreOverflow: [Int: CpuJiffies],
        load1: Double,
        load5: Double,
        load15: Double
    ) -> CpuMetrics {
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

    nonisolated static func parseHumanByteSize(_ raw: String) -> UInt64? {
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
}

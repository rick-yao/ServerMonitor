#if os(macOS)
import Darwin
import Foundation
import IOKit
import Metal

/// Native zero-SSH monitoring session that collects real-time telemetry directly from the local Mac
/// using Darwin/Mach/BSD/IOKit APIs (CPU per-core, Memory/Swap, Apple/Intel/AMD GPU via IOAccelerator,
/// Network interfaces via getifaddrs, Disk mounts & IOBlockStorageDriver I/O, Processes, and optional Docker/Podman).
public actor LocalMacMonitorSession: SSHMonitoringSession {
    public let serverId: UUID
    public nonisolated let events: AsyncStream<SSHSessionEvent>

    private let continuation: AsyncStream<SSHSessionEvent>.Continuation
    private let includeVirtualNetwork: @Sendable () -> Bool

    private var interval: RefreshInterval
    private var includeProcesses: Bool
    private var isPaused: Bool = false
    private var isStopped: Bool = false
    private var loopTask: Task<Void, Never>?

    // Delta state across samples
    private var previousCoreTicks: [(user: UInt64, system: UInt64, nice: UInt64, idle: UInt64)] = []
    private var previousNetCounters: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var sessionNetTotals: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var previousDiskBytes: (read: UInt64, write: UInt64)?
    private var previousSampleDate: Date?

    // Throttled local disk mounts (avoid triggering macOS CacheDelete / IOKit APFS scans every 1s)
    private var cachedDiskMounts: [DiskMountMetrics] = []
    private var lastDiskMountsPoll: Date?

    // Throttled local process state (avoid spawning setuid /bin/ps more often than every 3s)
    private var cachedProcessSummary: ProcessThreadSummary = .empty
    private var cachedTopProcesses: [ProcessEntry] = []
    private var lastProcessPoll: Date?

    // Throttled local container state (only queried every 10s if docker/podman binary exists)
    private var cachedContainers: ContainerSummary = .unavailable
    private var cachedContainerStats: [String: (cpu: Double?, memUsed: UInt64?, memLimit: UInt64?, memPct: Double?)] = [:]
    private var isLocalContainerStatsInFlight: Bool = false
    private var lastContainerPoll: Date?
    private var lastContainerStatsPoll: Date?
    private var resolvedContainerBinary: (kind: ContainerRuntimeKind, path: String)?
    private var hasProbedContainerBinary: Bool = false

    public init(
        serverId: UUID = ServerConfig.localHostID,
        initialInterval: RefreshInterval = .twoSeconds,
        includeProcesses: Bool = true,
        includeVirtualNetwork: @escaping @Sendable () -> Bool = { false }
    ) {
        self.serverId = serverId
        self.interval = initialInterval
        self.includeProcesses = includeProcesses
        self.includeVirtualNetwork = includeVirtualNetwork

        var capturedContinuation: AsyncStream<SSHSessionEvent>.Continuation!
        self.events = AsyncStream<SSHSessionEvent> { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
    }

    public func start() async {
        guard !isStopped else { return }
        loopTask?.cancel()
        isPaused = false
        resetDeltaState()

        continuation.yield(.stateChanged(.connected))
        continuation.yield(.staticInfo(Self.collectStaticInfo()))

        // Prime baseline counters so the first visible frame ~150ms later already has non-zero CPU/Net/Disk deltas.
        _ = sampleOnce(emit: false)

        loopTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            while !Task.isCancelled {
                guard let self else { break }
                if await self.shouldStop() { break }

                if await self.isCurrentlyPaused() {
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }

                await self.emitSampleFrame()
                let sleepSeconds = await self.currentIntervalSeconds()
                try? await Task.sleep(for: .seconds(sleepSeconds))
            }
        }
    }

    public func stop() async {
        isStopped = true
        loopTask?.cancel()
        loopTask = nil
        continuation.yield(.stateChanged(.disconnected))
        continuation.finish()
    }

    public nonisolated func terminateImmediately() {
        continuation.finish()
    }

    public func updateInterval(_ interval: RefreshInterval) async {
        self.interval = interval
    }

    public func setProcessCollectionEnabled(_ enabled: Bool) async {
        self.includeProcesses = enabled
        if !enabled {
            cachedProcessSummary = .empty
            cachedTopProcesses = []
            lastProcessPoll = nil
        }
    }

    public func pause() async {
        isPaused = true
    }

    public func resume() async {
        guard !isStopped else { return }
        let wasPaused = isPaused
        isPaused = false
        if wasPaused {
            resetDeltaState()
            _ = sampleOnce(emit: false)
        }
    }

    private func shouldStop() -> Bool { isStopped }
    private func isCurrentlyPaused() -> Bool { isPaused }
    private func currentIntervalSeconds() -> Int { max(1, interval.rawValue) }

    private func resetDeltaState() {
        previousCoreTicks.removeAll(keepingCapacity: true)
        previousNetCounters.removeAll(keepingCapacity: true)
        previousDiskBytes = nil
        previousSampleDate = nil
        lastProcessPoll = nil
        lastDiskMountsPoll = nil
    }

    private func emitSampleFrame() {
        guard !isStopped, !isPaused else { return }
        if let frame = sampleOnce(emit: true) {
            continuation.yield(.metricFrame(frame))
        }
    }

    // MARK: - Static System Info

    public static func collectStaticInfo() -> StaticSystemInfo {
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let versionLabel: String = if osVer.patchVersion > 0 {
            "\(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        } else {
            "\(osVer.majorVersion).\(osVer.minorVersion)"
        }
        let kernelRelease = sysctlString("kern.osrelease") ?? ""
        let kernel = kernelRelease.isEmpty ? "Darwin" : "Darwin \(kernelRelease)"
        let arch = sysctlString("hw.machine") ?? "arm64"
        let cpuModel = sysctlString("machdep.cpu.brand_string")
            ?? sysctlString("hw.model")
            ?? "Apple Silicon"
        let physical = max(1, sysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount)
        let logical = max(physical, sysctlInt("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount)

        let rawHost = ProcessInfo.processInfo.hostName
        let cleanHost = rawHost.hasSuffix(".local") ? String(rawHost.dropLast(6)) : rawHost
        let ips = collectInterfaceIPs()

        return StaticSystemInfo(
            hostname: cleanHost.isEmpty ? "localhost" : cleanHost,
            osName: "macOS",
            osVersion: versionLabel,
            kernelVersion: kernel,
            architecture: arch,
            cpuModel: cpuModel,
            physicalCores: physical,
            logicalCores: logical,
            sshTargetHost: "localhost",
            interfaceIPs: ips,
            hasVnstat: false
        )
    }

    // MARK: - Periodic Telemetry Collection

    private func sampleOnce(emit: Bool) -> ParsedMetricFrame? {
        let now = Date()
        let dt: Double = {
            if let prev = previousSampleDate {
                return max(0.05, now.timeIntervalSince(prev))
            }
            return 0
        }()
        previousSampleDate = now

        let cpu = sampleCPU()
        let memory = sampleMemory()
        let network = sampleNetwork(dt: dt)
        let diskIO = sampleDiskIO(dt: dt)

        guard emit else { return nil }

        let mounts = sampleDiskMountsThrottled(now: now)
        let thermal = MacThermalReader.sample()
        let gpus = Self.sampleGPUs(gpuTemperatureCelsius: thermal.gpuCelsius)
        let uptime = Self.sampleUptime()

        let (procSummary, topProcesses) = includeProcesses
            ? sampleProcessesThrottled(now: now)
            : (ProcessThreadSummary.empty, [])
        let containers = sampleContainersIfAvailable(now: now)

        let snapshot = MetricSnapshot(
            timestamp: now,
            uptimeSeconds: uptime,
            latencyMs: nil,
            cpu: cpu,
            memory: memory,
            network: network,
            diskMounts: mounts,
            diskIO: diskIO,
            processSummary: procSummary,
            topProcesses: topProcesses,
            containers: containers,
            gpus: gpus,
            thermal: thermal
        )
        let point = snapshot.toTimeSeriesPoint(includeVirtualNetwork: includeVirtualNetwork())
        return ParsedMetricFrame(snapshot: snapshot, point: point)
    }

    // MARK: - CPU (Mach host_processor_info + getloadavg)

    private func sampleCPU() -> CpuMetrics {
        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCPUInfo
        )

        var currentTicks: [(user: UInt64, system: UInt64, nice: UInt64, idle: UInt64)] = []
        if kr == KERN_SUCCESS, let info = cpuInfoPtr {
            defer {
                let byteSize = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
                vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
            }
            let count = Int(numCPUs)
            currentTicks.reserveCapacity(count)
            let stride = Int(CPU_STATE_MAX)
            for core in 0..<count {
                let base = core * stride
                let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
                let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
                let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
                let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
                currentTicks.append((user, system, nice, idle))
            }
        }

        var perCore: [CoreUsage] = []
        var aggUser: Double = 0
        var aggSystem: Double = 0
        var aggIdle: Double = 0
        var aggTotal: Double = 0

        if !currentTicks.isEmpty, previousCoreTicks.count == currentTicks.count {
            perCore.reserveCapacity(currentTicks.count)
            var sumUser: UInt64 = 0
            var sumSys: UInt64 = 0
            var sumIdle: UInt64 = 0
            var sumTotal: UInt64 = 0

            for idx in 0..<currentTicks.count {
                let cur = currentTicks[idx]
                let prev = previousCoreTicks[idx]
                let dUser = (cur.user >= prev.user ? cur.user - prev.user : 0)
                    &+ (cur.nice >= prev.nice ? cur.nice - prev.nice : 0)
                let dSys = cur.system >= prev.system ? cur.system - prev.system : 0
                let dIdle = cur.idle >= prev.idle ? cur.idle - prev.idle : 0
                let dTot = dUser &+ dSys &+ dIdle

                let corePct: Double = dTot > 0 ? min(100, max(0, (Double(dUser + dSys) / Double(dTot)) * 100.0)) : 0
                perCore.append(CoreUsage(id: idx, usagePercent: corePct))

                sumUser &+= dUser
                sumSys &+= dSys
                sumIdle &+= dIdle
                sumTotal &+= dTot
            }

            if sumTotal > 0 {
                let denom = Double(sumTotal)
                aggUser = min(100, max(0, (Double(sumUser) / denom) * 100.0))
                aggSystem = min(100, max(0, (Double(sumSys) / denom) * 100.0))
                aggIdle = min(100, max(0, (Double(sumIdle) / denom) * 100.0))
                aggTotal = min(100, max(0, aggUser + aggSystem))
            } else {
                aggIdle = 100
            }
        } else {
            perCore = (0..<currentTicks.count).map { CoreUsage(id: $0, usagePercent: 0) }
            aggIdle = 100
        }

        previousCoreTicks = currentTicks

        var loads = [Double](repeating: 0, count: 3)
        _ = getloadavg(&loads, 3)

        return CpuMetrics(
            totalPercent: aggTotal,
            userPercent: aggUser,
            systemPercent: aggSystem,
            iowaitPercent: 0,
            idlePercent: aggIdle,
            load1: loads[0],
            load5: loads[1],
            load15: loads[2],
            perCoreUsage: perCore
        )
    }

    // MARK: - Memory & Swap (Mach host_statistics64 + vm.swapusage)

    private func sampleMemory() -> MemoryMetrics {
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        let pageSize = UInt64(max(4096, sysconf(_SC_PAGESIZE)))

        var vmStat = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        var usedBytes: UInt64 = 0
        var cachedBytes: UInt64 = 0
        var compressedBytes: UInt64 = 0
        var availableBytes: UInt64 = totalBytes

        if kr == KERN_SUCCESS {
            let internalPages = UInt64(vmStat.internal_page_count)
            let purgeablePages = UInt64(vmStat.purgeable_count)
            let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
            let wiredPages = UInt64(vmStat.wire_count)
            let compPages = UInt64(vmStat.compressor_page_count)
            let externalPages = UInt64(vmStat.external_page_count)

            let appBytes = appPages &* pageSize
            let wiredBytes = wiredPages &* pageSize
            compressedBytes = compPages &* pageSize
            usedBytes = min(totalBytes, appBytes &+ wiredBytes &+ compressedBytes)
            cachedBytes = min(totalBytes > usedBytes ? totalBytes - usedBytes : 0, (externalPages &+ purgeablePages) &* pageSize)
            availableBytes = totalBytes > usedBytes ? (totalBytes - usedBytes) : 0
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapTotal: UInt64 = 0
        var swapUsed: UInt64 = 0
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapTotal = swap.xsu_total
            swapUsed = swap.xsu_used
        }

        return MemoryMetrics(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            availableBytes: availableBytes,
            cachedBytes: cachedBytes,
            buffersBytes: 0,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed
        )
    }

    // MARK: - Network Interfaces (BSD getifaddrs AF_LINK)

    private func sampleNetwork(dt: Double) -> NetworkMetrics {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return .empty
        }
        defer { freeifaddrs(ifaddrPtr) }

        var countersByName: [String: (rx: UInt64, tx: UInt64, isUp: Bool)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                let rx = UInt64(ifData.ifi_ibytes)
                let tx = UInt64(ifData.ifi_obytes)
                let isUp = (Int32(ifa.ifa_flags) & IFF_UP) != 0
                if let existing = countersByName[name] {
                    countersByName[name] = (existing.rx &+ rx, existing.tx &+ tx, existing.isUp || isUp)
                } else {
                    countersByName[name] = (rx, tx, isUp)
                }
            }
            cursor = ifa.ifa_next
        }

        var seenNames: Set<String> = []
        var interfaces: [NetworkInterfaceMetrics] = []
        interfaces.reserveCapacity(countersByName.count)

        for name in countersByName.keys.sorted() {
            guard let item = countersByName[name] else { continue }
            // Skip inactive zero-traffic interfaces to keep the NIC table clean
            if !item.isUp && item.rx == 0 && item.tx == 0 { continue }
            seenNames.insert(name)

            let isVirtual = Self.isVirtualMacInterface(name)
            var rxRate: Double = 0
            var txRate: Double = 0

            if let prev = previousNetCounters[name], dt > 0 {
                // `if_data.ifi_ibytes` is UInt32 on macOS — handle 32-bit wrap cleanly.
                let dRx = item.rx >= prev.rx
                    ? (item.rx - prev.rx)
                    : (UInt64(UInt32.max) &- prev.rx &+ item.rx &+ 1)
                let dTx = item.tx >= prev.tx
                    ? (item.tx - prev.tx)
                    : (UInt64(UInt32.max) &- prev.tx &+ item.tx &+ 1)

                // Guard against implausible counter reset spikes (> 50 GB/s)
                if Double(dRx) / dt < 50_000_000_000 {
                    rxRate = Double(dRx) / dt
                    let prevSess = sessionNetTotals[name] ?? (0, 0)
                    sessionNetTotals[name] = (prevSess.rx &+ dRx, prevSess.tx)
                }
                if Double(dTx) / dt < 50_000_000_000 {
                    txRate = Double(dTx) / dt
                    let prevSess = sessionNetTotals[name] ?? (0, 0)
                    sessionNetTotals[name] = (prevSess.rx, prevSess.tx &+ dTx)
                }
            }

            previousNetCounters[name] = (item.rx, item.tx)
            let sess = sessionNetTotals[name] ?? (0, 0)

            interfaces.append(NetworkInterfaceMetrics(
                name: name,
                isVirtual: isVirtual,
                rxBytesPerSec: rxRate,
                txBytesPerSec: txRate,
                bootRxBytes: item.rx,
                bootTxBytes: item.tx,
                sessionRxBytes: sess.rx,
                sessionTxBytes: sess.tx
            ))
        }

        // Prune vanished transient interfaces
        if previousNetCounters.count > seenNames.count {
            previousNetCounters = previousNetCounters.filter { seenNames.contains($0.key) }
            sessionNetTotals = sessionNetTotals.filter { seenNames.contains($0.key) }
        }

        // Sort active physical interfaces first (en0, en1...)
        interfaces.sort { lhs, rhs in
            if lhs.isVirtual != rhs.isVirtual { return !lhs.isVirtual }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return NetworkMetrics(interfaces: interfaces, vnstat: nil)
    }

    public static func isVirtualMacInterface(_ name: String) -> Bool {
        let prefixes = ["lo", "utun", "awdl", "llw", "anpi", "ap", "bridge", "gif", "stf", "XHC", "ipsec", "feth", "vmenet"]
        return prefixes.contains(where: { name.hasPrefix($0) })
    }

    private static func collectInterfaceIPs() -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var seen: Set<String> = []
        var ipv4s: [String] = []
        var ipv6s: [String] = []

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            if let addr = ifa.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                let name = String(cString: ifa.ifa_name)
                if (family == AF_INET || family == AF_INET6), !isVirtualMacInterface(name) {
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let len = socklen_t(addr.pointee.sa_len)
                    if getnameinfo(addr, len, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        var ip = String(cString: hostBuf)
                        if let pct = ip.firstIndex(of: "%") {
                            ip = String(ip[..<pct])
                        }
                        let lower = ip.lowercased()
                        if !ip.isEmpty,
                           !lower.hasPrefix("127."),
                           !lower.hasPrefix("169.254."),
                           !lower.hasPrefix("fe80:"),
                           lower != "::1",
                           seen.insert(ip).inserted {
                            if family == AF_INET {
                                ipv4s.append(ip)
                            } else {
                                ipv6s.append(ip)
                            }
                        }
                    }
                }
            }
            cursor = ifa.ifa_next
        }
        return ipv4s + ipv6s
    }

    // MARK: - Disk I/O (IOKit IOBlockStorageDriver) & Mounts (getmntinfo)

    private func sampleDiskIO(dt: Double) -> DiskIOMetrics {
        var readTotal: UInt64 = 0
        var writeTotal: UInt64 = 0

        if let matching = IOServiceMatching("IOBlockStorageDriver") {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    defer {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let props = propsRef?.takeRetainedValue() as? [String: Any],
                       let stats = props["Statistics"] as? [String: Any] {
                        if let r = stats["Bytes (Read)"] as? NSNumber {
                            readTotal &+= r.uint64Value
                        }
                        if let w = stats["Bytes (Write)"] as? NSNumber {
                            writeTotal &+= w.uint64Value
                        }
                    }
                }
            }
        }

        var readRate: Double = 0
        var writeRate: Double = 0
        if let prev = previousDiskBytes, dt > 0 {
            if readTotal >= prev.read {
                readRate = Double(readTotal - prev.read) / dt
            }
            if writeTotal >= prev.write {
                writeRate = Double(writeTotal - prev.write) / dt
            }
        }
        previousDiskBytes = (readTotal, writeTotal)

        return DiskIOMetrics(readBytesPerSec: readRate, writeBytesPerSec: writeRate)
    }

    private func sampleDiskMountsThrottled(now: Date) -> [DiskMountMetrics] {
        if let last = lastDiskMountsPoll,
           !cachedDiskMounts.isEmpty,
           now.timeIntervalSince(last) < 15.0 {
            return cachedDiskMounts
        }
        lastDiskMountsPoll = now
        let mounts = Self.sampleDiskMounts()
        cachedDiskMounts = mounts
        return mounts
    }

    private static func sampleDiskMounts() -> [DiskMountMetrics] {
        var mountsPtr: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&mountsPtr, MNT_NOWAIT))
        guard count > 0, let base = mountsPtr else { return [] }

        var mounts: [DiskMountMetrics] = []
        var seenMountPoints: Set<String> = []

        for i in 0..<count {
            var entry = base[i]
            let mountPoint = withUnsafePointer(to: &entry.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let device = withUnsafePointer(to: &entry.f_mntfromname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let fsType = withUnsafePointer(to: &entry.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
            }

            // Skip duplicate APFS Data volume (its capacity is already represented accurately on `/`)
            if mountPoint == "/System/Volumes/Data" { continue }
            guard seenMountPoints.insert(mountPoint).inserted else { continue }

            let blockSize = UInt64(entry.f_bsize)
            var totalBytes = UInt64(entry.f_blocks) &* blockSize
            var availBytes = UInt64(entry.f_bavail) &* blockSize

            // Use APFS-aware resourceValues for `/` and `/Volumes/*` so purgeable space matches macOS Finder
            if mountPoint == "/" || mountPoint.hasPrefix("/Volumes/") {
                let url = URL(fileURLWithPath: mountPoint)
                if let vals = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
                    if let t = vals.volumeTotalCapacity, t > 0 {
                        totalBytes = UInt64(t)
                    }
                    if let a = vals.volumeAvailableCapacityForImportantUsage, a >= 0 {
                        availBytes = min(totalBytes, UInt64(a))
                    }
                }
            }
            guard totalBytes > 0 else { continue }
            let usedBytes = totalBytes > availBytes ? (totalBytes - availBytes) : 0

            let isPseudo = fsType == "devfs"
                || fsType == "autofs"
                || fsType == "volfs"
                || mountPoint.hasPrefix("/System/Volumes/")
                || mountPoint.hasPrefix("/private/var/vm")
                || mountPoint.hasPrefix("/dev")

            mounts.append(DiskMountMetrics(
                device: device,
                mountPoint: mountPoint,
                filesystem: fsType,
                totalBytes: totalBytes,
                usedBytes: usedBytes,
                availableBytes: availBytes,
                isSystemPseudo: isPseudo
            ))
        }

        mounts.sort { lhs, rhs in
            if lhs.mountPoint == "/" { return true }
            if rhs.mountPoint == "/" { return false }
            if lhs.isSystemPseudo != rhs.isSystemPseudo { return !lhs.isSystemPseudo }
            return lhs.mountPoint < rhs.mountPoint
        }
        return mounts
    }

    // MARK: - GPU (IOKit IOAccelerator + Metal Fallback)

    private static func sampleGPUs(gpuTemperatureCelsius: Double? = nil) -> GPUSummary {
        guard let matching = IOServiceMatching("IOAccelerator") else {
            return .empty
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return .empty
        }
        defer { IOObjectRelease(iterator) }

        let fallbackMetalName = MTLCreateSystemDefaultDevice()?.name
        var devices: [GPUDeviceMetrics] = []
        var index = 0

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
                index += 1
            }

            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            let perf = props["PerformanceStatistics"] as? [String: Any] ?? [:]
            let rawModel = (props["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawModel?.isEmpty == false ? rawModel! : nil)
                ?? fallbackMetalName
                ?? "macOS GPU"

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
            let deviceUtil = numberDouble(perf["Device Utilization %"])
                ?? numberDouble(perf["GPU Activity(%)"])
            let rendererUtil = numberDouble(perf["Renderer Utilization %"])
            let tilerUtil = numberDouble(perf["Tiler Utilization %"])

            var engines: [GPUEngineMetric] = []
            if let r = rendererUtil {
                engines.append(GPUEngineMetric(id: "rcs", name: "3D / 渲染", utilizationPercent: min(100, max(0, r))))
            }
            if let t = tilerUtil {
                engines.append(GPUEngineMetric(id: "ccs", name: "Tiler / 几何", utilizationPercent: min(100, max(0, t))))
            }

            let inUseMem = numberUInt64(perf["In use system memory"]) ?? numberUInt64(perf["vramUsedBytes"])
            let allocMem = numberUInt64(perf["Alloc system memory"])
            let clockMHz = numberDouble(perf["Core Clock(MHz)"])
            let effectiveUtil = deviceUtil ?? engines.map(\.utilizationPercent).max()

            let isUnified = (vendor == .apple || vendor == .intel)
            let totalMemBytes: UInt64? = isUnified
                ? (allocMem.map { max($0, inUseMem ?? 0) })
                : numberUInt64(perf["vramFreeBytes"]).flatMap { free in inUseMem.map { $0 &+ free } }

            devices.append(GPUDeviceMetrics(
                id: "iokit-gpu-\(index)",
                cardName: "gpu\(index)",
                name: name,
                vendor: vendor,
                kind: kind,
                driver: vendor == .apple ? "AGXMetal" : "IOAccelerator",
                sriovVFCount: nil,
                utilizationPercent: effectiveUtil.map { min(100, max(0, $0)) },
                engines: engines,
                memoryUsedBytes: inUseMem,
                memoryTotalBytes: isUnified ? nil : totalMemBytes,
                memoryIsShared: isUnified,
                temperatureCelsius: gpuTemperatureCelsius,
                powerWatts: nil,
                clockMHz: clockMHz,
                maxClockMHz: nil,
                telemetrySource: .iokit,
                telemetryNote: vendor == .apple ? "Apple 统一内存架构" : nil
            ))
        }

        return GPUSummary(devices: devices)
    }

    // MARK: - Processes & Threads

    private func sampleProcessesThrottled(now: Date) -> (ProcessThreadSummary, [ProcessEntry]) {
        if let last = lastProcessPoll, now.timeIntervalSince(last) < 3.0 {
            return (cachedProcessSummary, cachedTopProcesses)
        }
        lastProcessPoll = now
        let sampled = Self.sampleProcesses()
        cachedProcessSummary = sampled.0
        cachedTopProcesses = sampled.1
        return sampled
    }

    private static func sampleProcesses() -> (ProcessThreadSummary, [ProcessEntry]) {
        // Fast native total process count via proc_listallpids
        let pidBufferCount = Int(proc_listallpids(nil, 0))
        let totalProcsHint = max(0, pidBufferCount)

        // Single lightweight `/bin/ps` sorted by CPU descending (top 20 + total count),
        // excluding the spawned `ps` process itself so it never pollutes Top Processes.
        let result = runQuickCommandWithPID("/bin/ps", arguments: ["-Arco", "pid=,user=,%cpu=,%mem=,comm="], timeoutSeconds: 1.5)
        guard let result, !result.output.isEmpty else {
            return (
                ProcessThreadSummary(totalProcesses: totalProcsHint, totalThreads: totalProcsHint, runningThreads: 0, blockedThreads: 0),
                []
            )
        }

        let selfPsPid = Int(result.pid)
        var top: [ProcessEntry] = []
        top.reserveCapacity(20)
        var totalListed = 0
        var activeCount = 0

        for rawLine in result.output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Split first 4 whitespace-delimited columns, keep remainder as command name (preserves spaces)
            let parts = splitLeadingFields(line, count: 4)
            guard parts.count == 5,
                  let pid = Int(parts[0]),
                  let cpuPct = Double(parts[2]),
                  let memPct = Double(parts[3]) else {
                continue
            }
            if pid == selfPsPid {
                continue
            }
            totalListed += 1
            if cpuPct >= 1.0 {
                activeCount += 1
            }

            if top.count < 20 {
                let user = parts[1]
                let cmdRaw = parts[4]
                let cmdName = (cmdRaw as NSString).lastPathComponent
                // Query thread count for Top 20 processes (best-effort via proc_pidinfo; 0/1 fallback if restricted)
                var taskInfo = proc_taskinfo()
                let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)
                let got = proc_pidinfo(Int32(pid), PROC_PIDTASKINFO, 0, &taskInfo, infoSize)
                let threads = got == infoSize ? max(1, Int(taskInfo.pti_threadnum)) : 1

                top.append(ProcessEntry(
                    pid: pid,
                    command: cmdName.isEmpty ? cmdRaw : cmdName,
                    user: user,
                    threadCount: threads,
                    cpuPercent: max(0, cpuPct),
                    memoryPercent: max(0, memPct)
                ))
            }
        }

        let totalProcesses = max(totalListed, totalProcsHint)
        // Best-effort total thread estimate across own/visible PIDs + top thread sum
        let sumTopThreads = top.reduce(0) { $0 + $1.threadCount }
        let totalThreads = max(totalProcesses, sumTopThreads + max(0, totalProcesses - top.count))

        return (
            ProcessThreadSummary(
                totalProcesses: totalProcesses,
                totalThreads: totalThreads,
                runningThreads: activeCount,
                blockedThreads: 0
            ),
            top
        )
    }

    // MARK: - Optional Local Containers (Docker / OrbStack / Podman, throttled every 10s)

    private func sampleContainersIfAvailable(now: Date) -> ContainerSummary {
        if !hasProbedContainerBinary {
            hasProbedContainerBinary = true
            let candidates: [(ContainerRuntimeKind, String)] = [
                (.docker, "/opt/homebrew/bin/docker"),
                (.docker, "/usr/local/bin/docker"),
                (.docker, "/Applications/OrbStack.app/Contents/MacOS/xbin/docker"),
                (.podman, "/opt/homebrew/bin/podman"),
                (.podman, "/usr/local/bin/podman")
            ]
            for (kind, path) in candidates where FileManager.default.isExecutableFile(atPath: path) {
                resolvedContainerBinary = (kind, path)
                break
            }
        }

        guard let binary = resolvedContainerBinary else {
            return .unavailable
        }

        if let last = lastContainerPoll, now.timeIntervalSince(last) < 10.0 {
            return cachedContainers
        }
        lastContainerPoll = now

        let psOut = Self.runQuickCommand(
            binary.path,
            arguments: ["ps", "-a", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Status}}\t{{.Ports}}"],
            timeoutSeconds: 1.5
        )
        guard let psOut else {
            // Daemon not running -> quietly keep unavailable so local Mac view stays uncluttered unless running
            cachedContainers = .unavailable
            return cachedContainers
        }

        var entries: [ContainerEntry] = []
        for rawLine in psOut.split(whereSeparator: \.isNewline) {
            let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 5 else { continue }
            let id = String(cols[0].prefix(12))
            let name = cols[1].trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let image = cols[2]
            let state = ContainerState(rawState: cols[3])
            let statusText = cols[4]
            let ports = cols.count > 5 ? cols[5] : ""
            entries.append(ContainerEntry(
                id: id,
                name: name.isEmpty ? id : name,
                image: image,
                state: state,
                statusText: statusText,
                ports: ports
            ))
        }

        if entries.isEmpty {
            cachedContainerStats.removeAll(keepingCapacity: true)
            cachedContainers = ContainerSummary(runtime: binary.kind, availability: .ok, containers: [])
        } else {
            // Merge latest async stats snapshot if available
            let mergedEntries: [ContainerEntry] = entries.map { entry in
                guard entry.state.isRunning, let stats = cachedContainerStats[entry.id] else {
                    return entry
                }
                var copy = entry
                copy.cpuPercent = stats.cpu
                copy.memoryUsedBytes = stats.memUsed
                copy.memoryLimitBytes = stats.memLimit
                copy.memoryPercent = stats.memPct
                return copy
            }
            cachedContainers = ContainerSummary(runtime: binary.kind, availability: .ok, containers: mergedEntries)

            let hasRunning = mergedEntries.contains { $0.state.isRunning }
            if hasRunning,
               !isLocalContainerStatsInFlight,
               (lastContainerStatsPoll == nil || now.timeIntervalSince(lastContainerStatsPoll!) >= 12.0) {
                isLocalContainerStatsInFlight = true
                lastContainerStatsPoll = now
                let binPath = binary.path
                Task.detached(priority: .utility) { [weak self] in
                    let statsOut = Self.runQuickCommand(
                        binPath,
                        arguments: ["stats", "--no-stream", "--format", "{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}"],
                        timeoutSeconds: 6.0
                    )
                    let parsed = Self.parseLocalContainerStats(statsOut ?? "")
                    await self?.applyLocalContainerStats(parsed)
                }
            }
        }
        return cachedContainers
    }

    private func applyLocalContainerStats(
        _ stats: [String: (cpu: Double?, memUsed: UInt64?, memLimit: UInt64?, memPct: Double?)]
    ) {
        isLocalContainerStatsInFlight = false
        guard !stats.isEmpty else { return }
        cachedContainerStats = stats
    }

    private static func parseLocalContainerStats(
        _ raw: String
    ) -> [String: (cpu: Double?, memUsed: UInt64?, memLimit: UInt64?, memPct: Double?)] {
        var map: [String: (cpu: Double?, memUsed: UInt64?, memLimit: UInt64?, memPct: Double?)] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4 else { continue }
            let id = String(cols[0].trimmingCharacters(in: .whitespaces).prefix(12))
            guard !id.isEmpty else { continue }
            let cpuStr = cols[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            let cpu = Double(cpuStr)
            let memPctStr = cols[3].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            let memPct = Double(memPctStr)
            let memParts = cols[2].split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
            let used = memParts.first.flatMap { parseHumanSize($0) }
            let limit = memParts.count > 1 ? parseHumanSize(memParts[1]) : nil
            map[id] = (cpu, used, limit, memPct)
        }
        return map
    }

    private static func parseHumanSize(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "--" else { return nil }
        var numEnd = trimmed.startIndex
        while numEnd < trimmed.endIndex {
            let ch = trimmed[numEnd]
            if ch.isNumber || ch == "." {
                numEnd = trimmed.index(after: numEnd)
            } else {
                break
            }
        }
        guard numEnd > trimmed.startIndex, let val = Double(trimmed[..<numEnd]) else { return nil }
        let unit = trimmed[numEnd...].trimmingCharacters(in: .whitespaces).lowercased()
        let mult: Double
        switch unit {
        case "b", "": mult = 1
        case "kib": mult = 1024
        case "kb": mult = 1000
        case "mib": mult = 1024 * 1024
        case "mb": mult = 1000 * 1000
        case "gib": mult = 1024 * 1024 * 1024
        case "gb": mult = 1000 * 1000 * 1000
        case "tib": mult = 1024 * 1024 * 1024 * 1024
        case "tb": mult = 1000 * 1000 * 1000 * 1000
        default: mult = 1
        }
        return UInt64(max(0, val * mult))
    }

    // MARK: - Local Container Control, Inspect & Live Logs

    private func resolveContainerBinary(preferred: ContainerRuntimeKind?) -> (kind: ContainerRuntimeKind, path: String)? {
        if let existing = resolvedContainerBinary,
           preferred == nil || existing.kind == preferred {
            return existing
        }
        let dockerPaths: [(ContainerRuntimeKind, String)] = [
            (.docker, "/opt/homebrew/bin/docker"),
            (.docker, "/usr/local/bin/docker"),
            (.docker, "/Applications/OrbStack.app/Contents/MacOS/xbin/docker")
        ]
        let podmanPaths: [(ContainerRuntimeKind, String)] = [
            (.podman, "/opt/homebrew/bin/podman"),
            (.podman, "/usr/local/bin/podman")
        ]
        let ordered = (preferred == .podman) ? (podmanPaths + dockerPaths) : (dockerPaths + podmanPaths)
        for item in ordered where FileManager.default.isExecutableFile(atPath: item.1) {
            resolvedContainerBinary = item
            hasProbedContainerBinary = true
            return item
        }
        return nil
    }

    public func executeContainerAction(
        _ action: ContainerAction,
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerEntry? {
        let safeID = try ContainerCommandBuilder.validateContainerID(containerId)
        guard let binary = resolveContainerBinary(preferred: runtime) else {
            throw ContainerControlError.runtimeUnavailable
        }
        let binPath = binary.path
        let actionResult = try await Self.runAsyncProcess(
            path: binPath,
            arguments: [action.cliVerb, safeID],
            timeoutSeconds: 30.0
        )
        guard actionResult.exitCode == 0 else {
            let errText = String(decoding: actionResult.stderr, as: UTF8.self)
            throw ContainerControlError.commandFailed(errText)
        }

        // Immediately fetch targeted container status so UI updates without waiting 10s
        let psResult = try? await Self.runAsyncProcess(
            path: binPath,
            arguments: ["ps", "-a", "--no-trunc", "--filter", "id=\(safeID)", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Status}}\t{{.Ports}}"],
            timeoutSeconds: 5.0
        )
        if let psResult, psResult.exitCode == 0 {
            let outStr = String(decoding: psResult.stdout, as: UTF8.self)
            if let entry = ContainerCommandBuilder.parseSinglePSRow(outStr) {
                lastContainerPoll = nil
                return entry
            }
        }
        lastContainerPoll = nil
        return nil
    }

    public func inspectContainer(
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerInspectInfo {
        let safeID = try ContainerCommandBuilder.validateContainerID(containerId)
        guard let binary = resolveContainerBinary(preferred: runtime) else {
            throw ContainerControlError.runtimeUnavailable
        }
        let result = try await Self.runAsyncProcess(
            path: binary.path,
            arguments: ["inspect", safeID],
            timeoutSeconds: 15.0
        )
        guard result.exitCode == 0 else {
            let errText = String(decoding: result.stderr, as: UTF8.self)
            throw ContainerControlError.commandFailed(errText)
        }
        return try ContainerInspectInfo.parseInspectJSON(result.stdout, runtime: binary.kind)
    }

    public func streamContainerLogs(
        containerId: String,
        runtime: ContainerRuntimeKind?,
        tailLines: Int,
        timestamps: Bool
    ) async throws -> AsyncThrowingStream<Data, Error> {
        let safeID = try ContainerCommandBuilder.validateContainerID(containerId)
        guard let binary = resolveContainerBinary(preferred: runtime) else {
            throw ContainerControlError.runtimeUnavailable
        }
        let clampedTail = max(10, min(tailLines, 5_000))
        var args = ["logs", "--follow", "--tail", "\(clampedTail)"]
        if timestamps {
            args.append("--timestamps")
        }
        args.append(safeID)
        let binPath = binary.path

        return AsyncThrowingStream { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binPath)
            proc.arguments = args

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            proc.standardInput = FileHandle.nullDevice

            let readHandle = pipe.fileHandleForReading
            let fd = readHandle.fileDescriptor
            if fd >= 0 {
                let flags = fcntl(fd, F_GETFL)
                if flags >= 0, (flags & O_NONBLOCK) == 0 {
                    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                }
            }

            final class LogPipeGuard: @unchecked Sendable {
                private let lock = NSLock()
                private let handle: FileHandle
                private var isClosed = false

                init(handle: FileHandle) {
                    self.handle = handle
                }

                func readAvailable() -> Data? {
                    lock.withLock {
                        guard !isClosed else { return nil }
                        let curFD = handle.fileDescriptor
                        guard curFD >= 0 else { return nil }
                        var buf = [UInt8](repeating: 0, count: 16_384)
                        let n = Darwin.read(curFD, &buf, buf.count)
                        if n > 0 {
                            return Data(buf.prefix(n))
                        }
                        return nil
                    }
                }

                func close() {
                    lock.withLock {
                        guard !isClosed else { return }
                        isClosed = true
                        handle.readabilityHandler = nil
                        try? handle.close()
                    }
                }
            }

            let pipeGuard = LogPipeGuard(handle: readHandle)

            readHandle.readabilityHandler = { _ in
                if let chunk = pipeGuard.readAvailable(), !chunk.isEmpty {
                    continuation.yield(chunk)
                }
            }

            proc.terminationHandler = { finished in
                pipeGuard.close()
                if finished.terminationStatus != 0 && finished.terminationReason == .exit {
                    continuation.finish(throwing: ContainerControlError.commandFailed("日志流已退出（状态码 \(finished.terminationStatus)）"))
                } else {
                    continuation.finish()
                }
            }

            continuation.onTermination = { _ in
                pipeGuard.close()
                if proc.isRunning {
                    proc.terminate()
                    let pid = proc.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
                        if proc.isRunning {
                            _ = kill(pid, SIGKILL)
                        }
                    }
                }
            }

            do {
                try proc.run()
            } catch {
                pipeGuard.close()
                continuation.finish(throwing: ContainerControlError.commandFailed(error.localizedDescription))
            }
        }
    }

    private static func runAsyncProcess(
        path: String,
        arguments: [String],
        timeoutSeconds: Double
    ) async throws -> (stdout: Data, stderr: Data, exitCode: Int32) {
        final class CancelGuard: @unchecked Sendable {
            private let lock = NSLock()
            private var process: Process?
            private var cancelled = false

            func install(_ proc: Process) -> Bool {
                lock.withLock {
                    if cancelled { return false }
                    process = proc
                    return true
                }
            }

            func clear() {
                lock.withLock { process = nil }
            }

            func cancel() {
                let proc: Process? = lock.withLock {
                    cancelled = true
                    let p = process
                    process = nil
                    return p
                }
                guard let proc, proc.isRunning else { return }
                proc.terminate()
                let pid = proc.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                    if proc.isRunning {
                        _ = kill(pid, SIGKILL)
                    }
                }
            }
        }

        let cancelGuard = CancelGuard()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    final class Box: @unchecked Sendable {
                        var stdout = Data()
                        var stderr = Data()
                    }
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: path)
                    proc.arguments = arguments
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe
                    proc.standardInput = FileHandle.nullDevice

                    guard cancelGuard.install(proc) else {
                        try? outPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForReading.close()
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let exited = DispatchSemaphore(value: 0)
                    proc.terminationHandler = { _ in exited.signal() }

                    do {
                        try proc.run()
                    } catch {
                        cancelGuard.clear()
                        proc.terminationHandler = nil
                        continuation.resume(throwing: ContainerControlError.commandFailed(error.localizedDescription))
                        return
                    }

                    let box = Box()
                    let group = DispatchGroup()
                    let outHandle = outPipe.fileHandleForReading
                    let errHandle = errPipe.fileHandleForReading

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stdout = outHandle.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stderr = errHandle.readDataToEndOfFile()
                        group.leave()
                    }

                    if exited.wait(timeout: .now() + timeoutSeconds) == .timedOut {
                        if proc.isRunning {
                            proc.terminate()
                        }
                        if exited.wait(timeout: .now() + 0.25) == .timedOut, proc.isRunning {
                            _ = kill(proc.processIdentifier, SIGKILL)
                        }
                        cancelGuard.clear()
                        try? outHandle.close()
                        try? errHandle.close()
                        continuation.resume(throwing: ContainerControlError.commandFailed("容器命令执行超时"))
                        return
                    }

                    cancelGuard.clear()
                    _ = group.wait(timeout: .now() + 1.0)
                    try? outHandle.close()
                    try? errHandle.close()
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: (box.stdout, box.stderr, proc.terminationStatus))
                    }
                }
            }
        } onCancel: {
            cancelGuard.cancel()
        }
    }

    // MARK: - Uptime & Low-Level Helpers

    private static func sampleUptime() -> Double {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else {
            return ProcessInfo.processInfo.systemUptime
        }
        let bootEpoch = Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000.0
        return max(0, Date().timeIntervalSince1970 - bootEpoch)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    private static func numberDouble(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func numberUInt64(_ value: Any?) -> UInt64? {
        (value as? NSNumber)?.uint64Value
    }

    private static func splitLeadingFields(_ line: String, count: Int) -> [String] {
        var fields: [String] = []
        fields.reserveCapacity(count + 1)
        var idx = line.startIndex
        let end = line.endIndex

        for _ in 0..<count {
            while idx < end && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            guard idx < end else { break }
            let start = idx
            while idx < end && !line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            fields.append(String(line[start..<idx]))
        }

        while idx < end && line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        if idx < end {
            fields.append(String(line[idx..<end]))
        }
        return fields
    }

    private static func runQuickCommand(_ path: String, arguments: [String], timeoutSeconds: TimeInterval) -> String? {
        runQuickCommandWithPID(path, arguments: arguments, timeoutSeconds: timeoutSeconds)?.output
    }

    private static func runQuickCommandWithPID(
        _ path: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> (output: String, pid: Int32)? {
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exited.signal()
        }

        do {
            try proc.run()
        } catch {
            proc.terminationHandler = nil
            return nil
        }

        let pid = proc.processIdentifier
        let readDone = DispatchSemaphore(value: 0)
        let box = DataBox()
        let readHandle = outPipe.fileHandleForReading

        // Drain stdout concurrently so large process tables (> 64KB pipe buffer) can never deadlock.
        DispatchQueue.global(qos: .utility).async {
            box.data = readHandle.readDataToEndOfFile()
            readDone.signal()
        }

        let waitResult = exited.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            if proc.isRunning {
                proc.terminate()
            }
            if exited.wait(timeout: .now() + 0.15) == .timedOut, proc.isRunning {
                _ = kill(pid, SIGKILL)
                _ = exited.wait(timeout: .now() + 0.1)
            }
            _ = readDone.wait(timeout: .now() + 0.2)
            try? readHandle.close()
            return nil
        }

        _ = readDone.wait(timeout: .now() + 0.5)
        try? readHandle.close()
        guard proc.terminationStatus == 0 else { return nil }
        guard let output = String(data: box.data, encoding: .utf8) else { return nil }
        return (output, pid)
    }
}

// MARK: - Native Local Mac Hardware Thermal Reader (Apple Silicon IOHID + Intel AppleSMC)

/// Zero-sudo, zero-subprocess macOS hardware thermal sensor reader.
/// - Apple Silicon: reads IOKit HID thermal event services (`PrimaryUsagePage = 0xff00, PrimaryUsage = 5`).
/// - Intel Mac fallback: reads standard `AppleSMC` temperature keys (`TC0P`/`TG0P`/`TH0a`/`TB0T`/`Ts0P`).
private enum MacThermalReader {
    private struct HIDAPI: @unchecked Sendable {
        typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
        typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
        typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
        typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
        typealias GetFloatValueFn = @convention(c) (CFTypeRef, UInt32) -> Double

        let create: CreateFn
        let setMatching: SetMatchingFn
        let copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn
        let copyEvent: CopyEventFn
        let getFloatValue: GetFloatValueFn

        static let shared: HIDAPI? = {
            guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
                  let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
                  let setMatchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
                  let copySvcsSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
                  let copyPropSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
                  let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
                  let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
                return nil
            }
            return HIDAPI(
                create: unsafeBitCast(createSym, to: CreateFn.self),
                setMatching: unsafeBitCast(setMatchSym, to: SetMatchingFn.self),
                copyServices: unsafeBitCast(copySvcsSym, to: CopyServicesFn.self),
                copyProperty: unsafeBitCast(copyPropSym, to: CopyPropertyFn.self),
                copyEvent: unsafeBitCast(copyEventSym, to: CopyEventFn.self),
                getFloatValue: unsafeBitCast(getFloatSym, to: GetFloatValueFn.self)
            )
        }()
    }

    static func sample() -> ThermalMetrics {
        if let hid = sampleAppleSiliconHID(), hid.hasTemperature {
            return hid
        }
        if let smc = sampleAppleSMC(), smc.hasTemperature {
            return smc
        }
        if let batTemp = sampleBatteryTempFromIOReg() {
            return ThermalMetrics(
                sensors: [ThermalSensorReading(id: "mac-battery", name: "电池", category: .battery, celsius: batTemp)]
            )
        }
        return .empty
    }

    private static func sampleAppleSiliconHID() -> ThermalMetrics? {
        guard let api = HIDAPI.shared,
              let clientUnmanaged = api.create(kCFAllocatorDefault) else {
            return nil
        }
        let client = clientUnmanaged.takeRetainedValue()
        let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        api.setMatching(client, matching as CFDictionary)

        guard let servicesUnmanaged = api.copyServices(client) else {
            return nil
        }
        let services = servicesUnmanaged.takeRetainedValue() as [AnyObject]
        guard !services.isEmpty else {
            return nil
        }

        var pCoreTemps: [Double] = []
        var eCoreTemps: [Double] = []
        var socTemps: [Double] = []
        var pmuDieTemps: [Double] = []
        var gpuTemps: [Double] = []
        var nandTemps: [Double] = []
        var batteryTemps: [Double] = []

        let kIOHIDEventTypeTemperature: Int64 = 15
        let kIOHIDEventFieldTemperatureLevel: UInt32 = 15 << 16

        for svc in services {
            guard let eventUnmanaged = api.copyEvent(svc, kIOHIDEventTypeTemperature, 0, 0) else {
                continue
            }
            let event = eventUnmanaged.takeRetainedValue()
            let temp = api.getFloatValue(event, kIOHIDEventFieldTemperatureLevel)
            guard temp.isFinite, temp >= 5.0, temp <= 125.0 else { continue }

            let product: String = {
                guard let propUnmanaged = api.copyProperty(svc, "Product" as CFString) else { return "" }
                return (propUnmanaged.takeRetainedValue() as? String) ?? ""
            }()
            let lower = product.lowercased()

            if lower.contains("pacc mtr") || lower.contains("pmu tdie") && lower.contains("cpu") {
                pCoreTemps.append(temp)
            } else if lower.contains("eacc mtr") {
                eCoreTemps.append(temp)
            } else if lower.contains("gpu mtr") {
                gpuTemps.append(temp)
            } else if lower.contains("soc mtr") || lower.contains("pmgr soc die") {
                socTemps.append(temp)
            } else if lower.contains("nand") {
                nandTemps.append(temp)
            } else if lower.contains("gas gauge battery") || lower.contains("battery") {
                batteryTemps.append(temp)
            } else if lower.contains("pmu tdie") || lower.contains("pmu2 tdie") {
                pmuDieTemps.append(temp)
            }
        }

        func average(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }

        let pCoreAvg = average(pCoreTemps)
        let eCoreAvg = average(eCoreTemps)
        let socAvg = average(socTemps)
        let pmuDieAvg = average(pmuDieTemps)
        let gpuAvg = average(gpuTemps)
        let nandAvg = average(nandTemps)
        let batteryAvg = average(batteryTemps) ?? sampleBatteryTempFromIOReg()

        let cpuCelsius: Double? = {
            if let p = pCoreAvg, let e = eCoreAvg {
                return (p + e) * 0.5
            }
            return pCoreAvg ?? eCoreAvg ?? pmuDieAvg ?? socAvg
        }()

        var sensors: [ThermalSensorReading] = []
        if let p = pCoreAvg {
            sensors.append(ThermalSensorReading(id: "mac-pacc", name: "CPU 性能核", category: .cpu, celsius: p))
        }
        if let e = eCoreAvg {
            sensors.append(ThermalSensorReading(id: "mac-eacc", name: "CPU 能效核", category: .cpu, celsius: e))
        }
        if pCoreAvg == nil && eCoreAvg == nil, let die = pmuDieAvg {
            sensors.append(ThermalSensorReading(id: "mac-die", name: "CPU 核心", category: .cpu, celsius: die))
        }
        if let gpu = gpuAvg {
            sensors.append(ThermalSensorReading(id: "mac-gpu", name: "GPU 核心", category: .gpu, celsius: gpu))
        }
        if let soc = socAvg {
            sensors.append(ThermalSensorReading(id: "mac-soc", name: "SoC 芯片", category: .motherboard, celsius: soc))
        }
        if let nand = nandAvg {
            sensors.append(ThermalSensorReading(id: "mac-nand", name: "SSD 闪存", category: .disk, celsius: nand))
        }
        if let bat = batteryAvg {
            sensors.append(ThermalSensorReading(id: "mac-battery", name: "电池", category: .battery, celsius: bat))
        }

        guard cpuCelsius != nil || gpuAvg != nil || socAvg != nil || !sensors.isEmpty else {
            return nil
        }
        return ThermalMetrics(
            cpuCelsius: cpuCelsius,
            gpuCelsius: gpuAvg,
            systemCelsius: socAvg,
            sensors: sensors
        )
    }

    // MARK: - Intel Mac AppleSMC Fallback (Exact 80-byte C struct layout)

    private struct SMCVers {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCPLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var pad0: UInt8 = 0
        var pad1: UInt8 = 0
        var pad2: UInt8 = 0
    }

    private struct SMCKeyData {
        var key: UInt32 = 0
        var vers = SMCVers()
        var pLimitData = SMCPLimitData()
        var keyInfo = SMCKeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var pad: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func sampleAppleSMC() -> ThermalMetrics? {
        guard MemoryLayout<SMCKeyData>.size == 80,
              let matching = IOServiceMatching("AppleSMC") else {
            return nil
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else {
            return nil
        }
        defer { IOServiceClose(conn) }

        func readKey(_ key: String) -> Double? {
            var input = SMCKeyData()
            var output = SMCKeyData()
            input.key = fourCC(key)
            input.data8 = 9 // kSMCGetKeyInfo
            var outSize = MemoryLayout<SMCKeyData>.size
            guard IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCKeyData>.size, &output, &outSize) == KERN_SUCCESS,
                  output.result == 0 else {
                return nil
            }
            let dataSize = output.keyInfo.dataSize
            let dataType = output.keyInfo.dataType
            input.keyInfo.dataSize = dataSize
            input.data8 = 5 // kSMCReadKey
            outSize = MemoryLayout<SMCKeyData>.size
            guard IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCKeyData>.size, &output, &outSize) == KERN_SUCCESS,
                  output.result == 0 else {
                return nil
            }
            let val: Double?
            if dataType == fourCC("sp78") && dataSize == 2 {
                let raw = (Int16(output.bytes.0) << 8) | Int16(output.bytes.1)
                val = Double(raw) / 256.0
            } else if dataType == fourCC("flt ") && dataSize == 4 {
                let bits = UInt32(output.bytes.0)
                    | (UInt32(output.bytes.1) << 8)
                    | (UInt32(output.bytes.2) << 16)
                    | (UInt32(output.bytes.3) << 24)
                val = Double(Float(bitPattern: bits))
            } else {
                val = nil
            }
            guard let v = val, v.isFinite, v >= 5.0, v <= 125.0 else { return nil }
            return v
        }

        func firstKey(_ keys: [String]) -> Double? {
            for k in keys {
                if let v = readKey(k) { return v }
            }
            return nil
        }

        let cpuTemp = firstKey(["TC0P", "TC0D", "TC0E", "TC0F", "TCXC", "TC0C"])
        let gpuTemp = firstKey(["TG0P", "TG0D", "TG0E", "TG0F"])
        let sysTemp = firstKey(["Ts0P", "Ta0P", "TA0P", "Tm0P"])
        let ssdTemp = firstKey(["TH0a", "TH0b", "TH0A", "TH0B"])
        let batTemp = firstKey(["TB0T", "TB1T", "TB2T"]) ?? sampleBatteryTempFromIOReg()

        var sensors: [ThermalSensorReading] = []
        if let c = cpuTemp {
            sensors.append(ThermalSensorReading(id: "smc-cpu", name: "CPU 封装", category: .cpu, celsius: c))
        }
        if let g = gpuTemp {
            sensors.append(ThermalSensorReading(id: "smc-gpu", name: "GPU 核心", category: .gpu, celsius: g))
        }
        if let s = sysTemp {
            sensors.append(ThermalSensorReading(id: "smc-sys", name: "系统主板", category: .motherboard, celsius: s))
        }
        if let d = ssdTemp {
            sensors.append(ThermalSensorReading(id: "smc-ssd", name: "SSD 闪存", category: .disk, celsius: d))
        }
        if let b = batTemp {
            sensors.append(ThermalSensorReading(id: "smc-bat", name: "电池", category: .battery, celsius: b))
        }

        guard !sensors.isEmpty else { return nil }
        return ThermalMetrics(
            cpuCelsius: cpuTemp,
            gpuCelsius: gpuTemp,
            systemCelsius: sysTemp,
            sensors: sensors
        )
    }

    private static func sampleBatteryTempFromIOReg() -> Double? {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any],
              let raw = (props["Temperature"] as? NSNumber)?.doubleValue else {
            return nil
        }
        let celsius = raw > 200.0 ? (raw / 100.0) : raw
        guard celsius.isFinite, celsius >= 5.0, celsius <= 95.0 else { return nil }
        return celsius
    }
}
#endif

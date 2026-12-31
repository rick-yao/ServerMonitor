import Foundation
import Testing
@testable import ServerMonitor

@Suite("RemoteCollectorScript & LinuxMetricsParser Tests")
struct MetricsParserTests {

    // MARK: - Shell Script Validation

    @Test("Generated POSIX sh collector script passes sh -n syntax check and contains zero sudo or external IP calls")
    func collectorScriptSyntaxAndSafety() throws {
        let provider = RemoteCollectorScriptProvider()
        #expect(provider.staticBeginMarker == "===SM_STATIC_START===")
        #expect(provider.staticEndMarker == "===SM_STATIC_END===")
        #expect(provider.frameBeginMarker == "===SM_FRAME_START===")
        #expect(provider.frameEndMarker == "===SM_FRAME_END===")

        for includeProcs in [true, false] {
            let script = provider.makeCollectorScript(intervalSeconds: 2, includeProcesses: includeProcs)

            // Safety invariants: zero sudo, zero external public-IP network calls
            #expect(!script.contains("sudo"))
            #expect(!script.contains("curl"))
            #expect(!script.contains("wget"))
            #expect(!script.contains("ifconfig.me"))
            #expect(!script.contains("ipify"))

            // Required frame delimiters
            #expect(script.contains("===SM_STATIC_START==="))
            #expect(script.contains("===SM_STATIC_END==="))
            #expect(script.contains("===SM_FRAME_START==="))
            #expect(script.contains("===SM_FRAME_END==="))
            #expect(script.contains("---STAT---"))
            #expect(script.contains("---MEMINFO---"))
            #expect(script.contains("---NETDEV---"))
            #expect(script.contains("---DISKSTATS---"))
            #expect(script.contains("---DF---"))
            #expect(script.contains("---VNSTAT---"))

            if includeProcs {
                #expect(script.contains("---PROCS---"))
                // Linux uses zero-ps /proc delta sampling (avoids `ps` self-reporting 100% CPU)
                #expect(!script.contains("ps -eo"))
                #expect(script.contains("/proc/[0-9]*"))
                #expect(script.contains("PROC_STATE_FILE"))
                // Remote macOS excludes collector shell descendants via ppid
                #expect(script.contains("ps -Arco pid=,ppid=,pcpu=,pmem=,user=,comm="))
            } else {
                #expect(!script.contains("---PROCS---"))
            }

            // Validate syntax via /bin/sh -n
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n"]

            let stdinPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardError = stderrPipe

            try process.run()
            stdinPipe.fileHandleForWriting.write(Data(script.utf8))
            try stdinPipe.fileHandleForWriting.close()
            process.waitUntilExit()

            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
            #expect(process.terminationStatus == 0, "sh -n failed: \(stderrText)")
        }
    }

    // MARK: - Static System Info (Debian 12 & Ubuntu 24.04)

    @Test("Parses Debian 12 static header accurately including IP filtering and vnstat detection")
    func parsesDebian12StaticHeader() throws {
        let parser = LinuxMetricsParser()
        let raw = """
        ===SM_STATIC_START===
        ---HOSTNAME---
        prod-tokyo-web-01
        ---OS_RELEASE---
        PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
        NAME="Debian GNU/Linux"
        VERSION_ID="12"
        VERSION="12 (bookworm)"
        ID=debian
        ---UNAME---
        6.1.0-28-amd64
        x86_64
        ---CPUINFO---
        model_name=AMD EPYC 7763 64-Core Processor
        physical_cores=4
        logical_cores=8
        ---IPS---
        1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever
        2: eth0    inet 203.0.113.42/24 brd 203.0.113.255 scope global eth0\\       valid_lft forever preferred_lft forever
        2: eth0    inet6 fe80::5054:ff:fe12:3456/64 scope link\\       valid_lft forever preferred_lft forever
        2: eth0    inet6 2001:db8::42/64 scope global dynamic\\       valid_lft forever preferred_lft forever
        3: docker0    inet 172.17.0.1/16 brd 172.17.255.255 scope global docker0\\       valid_lft forever preferred_lft forever
        ---VNSTAT_CHECK---
        1
        ===SM_STATIC_END===
        """

        let info = try parser.parseStaticHeader(raw, sshTargetHost: "203.0.113.42")
        #expect(info.hostname == "prod-tokyo-web-01")
        #expect(info.osName == "Debian GNU/Linux 12 (bookworm)")
        #expect(info.osVersion == "12")
        #expect(info.osDisplayString == "Debian GNU/Linux 12 (bookworm)")
        #expect(info.kernelVersion == "6.1.0-28-amd64")
        #expect(info.architecture == "x86_64")
        #expect(info.cpuModel == "AMD EPYC 7763 64-Core Processor")
        #expect(info.physicalCores == 4)
        #expect(info.logicalCores == 8)
        #expect(info.sshTargetHost == "203.0.113.42")
        #expect(info.interfaceIPs == ["203.0.113.42", "2001:db8::42", "172.17.0.1"])
        #expect(info.hasVnstat == true)
    }

    @Test("Parses Ubuntu 24.04 static header with hostname -I fallback and raw /proc/cpuinfo")
    func parsesUbuntu2404StaticHeader() throws {
        let parser = LinuxMetricsParser()
        let raw = """
        ---HOSTNAME---
        eu-compute-04
        ---OS_RELEASE---
        PRETTY_NAME="Ubuntu 24.04.1 LTS"
        NAME="Ubuntu"
        VERSION_ID="24.04"
        VERSION="24.04.1 LTS (Noble Numbat)"
        ---UNAME---
        6.8.0-49-generic
        aarch64
        ---CPUINFO---
        processor	: 0
        model name	: ARM Neoverse-N1
        physical id	: 0
        core id		: 0

        processor	: 1
        model name	: ARM Neoverse-N1
        physical id	: 0
        core id		: 1
        ---IPS---
        198.51.100.88 127.0.0.1 fe80::1 10.0.1.5 169.254.1.2 ::1
        ---VNSTAT_CHECK---
        0
        """

        let info = try parser.parseStaticHeader(raw, sshTargetHost: "198.51.100.88")
        #expect(info.hostname == "eu-compute-04")
        #expect(info.osName == "Ubuntu 24.04.1 LTS")
        #expect(info.osVersion == "24.04")
        #expect(info.kernelVersion == "6.8.0-49-generic")
        #expect(info.architecture == "aarch64")
        #expect(info.cpuModel == "ARM Neoverse-N1")
        #expect(info.physicalCores == 2)
        #expect(info.logicalCores == 2)
        #expect(info.interfaceIPs == ["198.51.100.88", "10.0.1.5"])
        #expect(info.hasVnstat == false)
    }

    // MARK: - Multi-Frame CPU, Memory, Network, Disk & Process Math

    @Test("Computes exact CPU breakdown, per-core usage, memory, network deltas/session totals, disk I/O, mounts, and processes across Debian 12 frames")
    func parsesMultiFrameDebianMetrics() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_002)
        let t3 = Date(timeIntervalSince1970: 1_700_000_004)

        let vnstatV2 = """
        {"vnstatversion":"2.10","jsonversion":"2","interfaces":[{"name":"eth0","alias":"","traffic":{"day":[{"id":1,"date":{"year":2026,"month":12,"day":23},"rx":1000,"tx":2000},{"id":2,"date":{"year":2026,"month":12,"day":24},"rx":5000000,"tx":9000000}],"month":[{"id":1,"date":{"year":2026,"month":11},"rx":10000,"tx":20000},{"id":2,"date":{"year":2026,"month":12},"rx":50000000,"tx":90000000}]}}]}
        """

        // Frame 1 (initial baseline, includes vnstat v2)
        let frame1Raw = """
        ===SM_FRAME_START===
        ---TIMESTAMP---
        1700000000000
        ---UPTIME---
        86400.50 172000.00
        ---LOADAVG---
        0.52 0.44 0.39 2/248 18421
        ---STAT---
        cpu  1000 100 500 8000 200 10 20 0 0 0
        cpu0 500 50 250 4000 100 5 10 0 0 0
        cpu1 500 50 250 4000 100 5 10 0 0 0
        procs_running 2
        procs_blocked 1
        ---MEMINFO---
        MemTotal:       16384000 kB
        MemFree:         2048000 kB
        MemAvailable:    6144000 kB
        Buffers:          512000 kB
        Cached:          3072000 kB
        SReclaimable:     512000 kB
        SwapTotal:       4096000 kB
        SwapFree:        3072000 kB
        ---NETDEV---
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo: 1000000   1000    0    0    0     0          0         0 1000000   1000    0    0    0     0       0          0
          eth0:100000000 100000   0    0    0     0          0         0 200000000 150000  0    0    0     0       0          0
        docker0: 500000    500    0    0    0     0          0         0  600000    600    0    0    0     0       0          0
        veth9a2b: 200000   200    0    0    0     0          0         0  300000    300    0    0    0     0       0          0
        tailscale0: 10000   10    0    0    0     0          0         0   20000     20    0    0    0     0       0          0
        ---DISKSTATS---
           8       0 sda 100 0 1000 10 200 0 2000 20 0 30 30 0 0 0 0
           8       1 sda1 95 0 950 9 190 0 1900 19 0 28 28 0 0 0 0
         259       0 nvme0n1 50 0 500 5 60 0 600 6 0 10 10 0 0 0 0
         259       1 nvme0n1p1 45 0 450 4 55 0 550 5 0 9 9 0 0 0 0
         252       0 vda 10 0 100 1 20 0 200 2 0 3 3 0 0 0 0
         252       1 vda1 9 0 90 1 18 0 180 2 0 3 3 0 0 0 0
           7       0 loop0 5 0 50 1 0 0 0 0 0 1 1 0 0 0 0
         253       0 dm-0 90 0 900 8 180 0 1800 18 0 25 25 0 0 0 0
        ---DF---
        Filesystem     Type     1B-blocks        Used   Available Capacity Mounted on
        /dev/sda1      ext4   85899345920 34359738368 47244640256      43% /
        /dev/nvme0n1p1 xfs   214748364800 53687091200 161061273600     25% /mnt/data disk
        tmpfs          tmpfs   8388608000     1048576  8387559424       1% /dev/shm
        /dev/loop0     squashfs  66977792    66977792           0     100% /snap/core20/2318
        overlay        overlay 85899345920 34359738368 47244640256     43% /var/lib/docker/overlay2/abc/merged
        cgroup2        cgroup2          0           0           0       - /sys/fs/cgroup
        ---PROCS---
        PROCS_TOTAL=142
        THREADS_TOTAL=389
         1842 12 34.5  6.2 postgres postgres
          912  4 12.1  1.8 www-data nginx
         2105  8  4.0  2.4 root     Web Worker
        ---VNSTAT---
        \(vnstatV2)
        ===SM_FRAME_END===
        """

        // Frame 1: first frame should have 0 rates & 0 session network bytes, but accurate memory, mounts, procs, vnstat
        let parsed1 = try await parser.parseMetricFrame(
            frame1Raw,
            timestamp: t1,
            latencyMs: 12.5,
            includeVirtualNetwork: false
        )
        let s1 = parsed1.snapshot
        #expect(s1.uptimeSeconds == 86400.50)
        #expect(s1.latencyMs == 12.5)
        #expect(s1.cpu.totalPercent == 0)
        #expect(s1.cpu.idlePercent == 100)
        #expect(s1.cpu.perCoreUsage.count == 2)
        #expect(s1.cpu.load1 == 0.52)
        #expect(s1.cpu.load5 == 0.44)
        #expect(s1.cpu.load15 == 0.39)

        // Memory & Swap math (KiB * 1024)
        #expect(s1.memory.totalBytes == 16_384_000 * 1024)
        #expect(s1.memory.availableBytes == 6_144_000 * 1024)
        #expect(s1.memory.usedBytes == (16_384_000 - 6_144_000) * 1024)
        #expect(s1.memory.buffersBytes == 512_000 * 1024)
        #expect(s1.memory.cachedBytes == (3_072_000 + 512_000) * 1024) // Cached + SReclaimable
        #expect(s1.memory.swapTotalBytes == 4_096_000 * 1024)
        #expect(s1.memory.swapUsedBytes == 1_024_000 * 1024)

        // Virtual NIC classification
        let nicByName = Dictionary(uniqueKeysWithValues: s1.network.interfaces.map { ($0.name, $0) })
        #expect(nicByName["eth0"]?.isVirtual == false)
        #expect(nicByName["lo"]?.isVirtual == true)
        #expect(nicByName["docker0"]?.isVirtual == true)
        #expect(nicByName["veth9a2b"]?.isVirtual == true)
        #expect(nicByName["tailscale0"]?.isVirtual == true)
        #expect(nicByName["eth0"]?.rxBytesPerSec == 0)
        #expect(nicByName["eth0"]?.sessionRxBytes == 0)
        #expect(nicByName["eth0"]?.bootRxBytes == 100_000_000)

        // vnstat v2 parsing
        #expect(s1.network.vnstat?.todayRxBytes == 5_000_000)
        #expect(s1.network.vnstat?.todayTxBytes == 9_000_000)
        #expect(s1.network.vnstat?.monthRxBytes == 50_000_000)
        #expect(s1.network.vnstat?.monthTxBytes == 90_000_000)
        #expect(s1.network.vnstat?.interfaceName == "eth0")

        // Disk mounts & pseudo-FS filtering (including mount point with space!)
        #expect(s1.diskMounts.count == 6)
        let realMounts = s1.filteredDiskMounts(showAll: false)
        #expect(realMounts.count == 2)
        #expect(realMounts[0].mountPoint == "/")
        #expect(realMounts[1].mountPoint == "/mnt/data disk")
        #expect(realMounts[1].filesystem == "xfs")
        let pseudoMounts = s1.diskMounts.filter(\.isSystemPseudo)
        #expect(pseudoMounts.count == 4)

        // Processes & threads
        #expect(s1.processSummary.totalProcesses == 142)
        #expect(s1.processSummary.totalThreads == 389)
        #expect(s1.processSummary.runningThreads == 2)
        #expect(s1.processSummary.blockedThreads == 1)
        #expect(s1.topProcesses.count == 3)
        #expect(s1.topProcesses[0] == ProcessEntry(pid: 1842, command: "postgres", user: "postgres", threadCount: 12, cpuPercent: 34.5, memoryPercent: 6.2))
        #expect(s1.topProcesses[2].command == "Web Worker")

        // Frame 2 (dt = 2.0s; NO ---VNSTAT--- section -> should preserve cached vnstat!)
        // Aggregate CPU deltas:
        //   dUser = (1035-1000) + (105-100) = 40
        //   dSystem = (512-500) + (13-10) + (25-20) + (0-0) = 20
        //   dIowait = (210-200) = 10
        //   dIdle = (8130-8000) = 130
        //   dTotal = 200 -> user=20%, system=10%, iowait=5%, total=35%, idle=65%
        // cpu0 deltas: dUser=50, dSystem=20, dIowait=10, dIdle=20 -> dTotal=100 -> 80%
        // cpu1 deltas: dUser=10, dSystem=0, dIowait=0, dIdle=90 -> dTotal=100 -> 10%
        // Network eth0 deltas over 2s: dRx = 4_000_000 -> 2_000_000 B/s; dTx = 6_000_000 -> 3_000_000 B/s
        // Diskstats over 2s (whole disks ONLY: sda + nvme0n1 + vda; sda1/nvme0n1p1/vda1/loop0/dm-0 ignored!):
        //   sda: dRead=200, dWrite=400
        //   nvme0n1: dRead=100, dWrite=200
        //   vda: dRead=100, dWrite=0
        //   Total whole-disk sectors: read=400 (204,800 B -> 102,400 B/s), write=600 (307,200 B -> 153,600 B/s)
        let frame2Raw = """
        ===SM_FRAME_START===
        ---TIMESTAMP---
        1700000002000
        ---UPTIME---
        86402.50 172003.00
        ---LOADAVG---
        0.60 0.48 0.40 3/250 18499
        ---STAT---
        cpu  1035 105 512 8130 210 13 25 0 0 0
        cpu0 545 55 265 4020 110 7 13 0 0 0
        cpu1 510 50 250 4090 100 5 10 0 0 0
        procs_running 3
        procs_blocked 0
        ---MEMINFO---
        MemTotal:       16384000 kB
        MemFree:         2048000 kB
        MemAvailable:    6144000 kB
        Buffers:          512000 kB
        Cached:          3072000 kB
        SReclaimable:     512000 kB
        SwapTotal:       4096000 kB
        SwapFree:        3072000 kB
        ---NETDEV---
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo: 1002000   1010    0    0    0     0          0         0 1002000   1010    0    0    0     0       0          0
          eth0:104000000 103000   0    0    0     0          0         0 206000000 155000  0    0    0     0       0          0
        docker0: 700000    700    0    0    0     0          0         0  900000    900    0    0    0     0       0          0
        ---DISKSTATS---
           8       0 sda 150 0 1200 15 250 0 2400 25 0 35 35 0 0 0 0
           8       1 sda1 145 0 1150 14 240 0 2300 24 0 33 33 0 0 0 0
         259       0 nvme0n1 70 0 600 7 80 0 800 8 0 12 12 0 0 0 0
         259       1 nvme0n1p1 65 0 550 6 75 0 750 7 0 11 11 0 0 0 0
         252       0 vda 20 0 200 2 20 0 200 2 0 4 4 0 0 0 0
         252       1 vda1 19 0 190 2 18 0 180 2 0 4 4 0 0 0 0
           7       0 loop0 50 0 500 5 0 0 0 0 0 5 5 0 0 0 0
         253       0 dm-0 140 0 1100 13 230 0 2200 23 0 30 30 0 0 0 0
        ---DF---
        Filesystem     Type     1B-blocks        Used   Available Capacity Mounted on
        /dev/sda1      ext4   85899345920 34359738368 47244640256      43% /
        ===SM_FRAME_END===
        """

        let parsed2 = try await parser.parseMetricFrame(
            frame2Raw,
            timestamp: t2,
            latencyMs: 11.0,
            includeVirtualNetwork: false
        )
        let s2 = parsed2.snapshot

        #expect(abs(s2.cpu.userPercent - 20.0) < 0.001)
        #expect(abs(s2.cpu.systemPercent - 10.0) < 0.001)
        #expect(abs(s2.cpu.iowaitPercent - 5.0) < 0.001)
        #expect(abs(s2.cpu.totalPercent - 35.0) < 0.001)
        #expect(abs(s2.cpu.idlePercent - 65.0) < 0.001)
        #expect(s2.cpu.perCoreUsage.count == 2)
        #expect(abs(s2.cpu.perCoreUsage[0].usagePercent - 80.0) < 0.001)
        #expect(abs(s2.cpu.perCoreUsage[1].usagePercent - 10.0) < 0.001)

        // Network rates & session accumulation
        let eth0Frame2 = try #require(s2.network.interfaces.first(where: { $0.name == "eth0" }))
        #expect(abs(eth0Frame2.rxBytesPerSec - 2_000_000.0) < 0.01)
        #expect(abs(eth0Frame2.txBytesPerSec - 3_000_000.0) < 0.01)
        #expect(eth0Frame2.sessionRxBytes == 4_000_000)
        #expect(eth0Frame2.sessionTxBytes == 6_000_000)
        #expect(eth0Frame2.bootRxBytes == 104_000_000)
        #expect(eth0Frame2.bootTxBytes == 206_000_000)

        // TimeSeriesPoint should exclude virtual NICs (docker0/lo) since includeVirtualNetwork == false
        #expect(abs(parsed2.point.netRxBytesPerSec - 2_000_000.0) < 0.01)
        #expect(abs(parsed2.point.netTxBytesPerSec - 3_000_000.0) < 0.01)

        // Cached vnstat preserved across frames without ---VNSTAT---
        #expect(s2.network.vnstat?.todayRxBytes == 5_000_000)
        #expect(s2.network.vnstat?.monthTxBytes == 90_000_000)

        // Disk I/O math with partition & dm-0/loop0 deduplication
        #expect(abs(s2.diskIO.readBytesPerSec - 102_400.0) < 0.01)
        #expect(abs(s2.diskIO.writeBytesPerSec - 153_600.0) < 0.01)
        #expect(abs(parsed2.point.diskReadBytesPerSec - 102_400.0) < 0.01)
        #expect(abs(parsed2.point.diskWriteBytesPerSec - 153_600.0) < 0.01)

        // When ---PROCS--- is omitted, totalThreads falls back to /proc/loadavg (250)
        #expect(s2.processSummary.totalThreads == 250)
        #expect(s2.processSummary.runningThreads == 3)
        #expect(s2.topProcesses.isEmpty)

        // Frame 3 (dt = 2.0s): verify session cumulative traffic keeps adding across frames
        let frame3Raw = """
        ---TIMESTAMP---
        1700000004000
        ---UPTIME---
        86404.50 172006.00
        ---LOADAVG---
        0.55 0.47 0.40 1/249 18510
        ---STAT---
        cpu  1035 105 512 8330 210 13 25 0 0 0
        procs_running 1
        procs_blocked 0
        ---NETDEV---
          eth0: 106000000 105000 0 0 0 0 0 0 210000000 158000 0 0 0 0 0 0
        """

        let parsed3 = try await parser.parseMetricFrame(
            frame3Raw,
            timestamp: t3,
            latencyMs: nil,
            includeVirtualNetwork: false
        )
        let eth0Frame3 = try #require(parsed3.snapshot.network.interfaces.first(where: { $0.name == "eth0" }))
        #expect(abs(eth0Frame3.rxBytesPerSec - 1_000_000.0) < 0.01)
        #expect(abs(eth0Frame3.txBytesPerSec - 2_000_000.0) < 0.01)
        #expect(eth0Frame3.sessionRxBytes == 6_000_000)
        #expect(eth0Frame3.sessionTxBytes == 10_000_000)
    }

    // MARK: - vnstat v1 & Fallback / Edge Cases

    @Test("Parses vnstat JSON v1 schema (KiB units, plural days/months) and resets cleanly")
    func parsesVnstatV1AndReset() async throws {
        let parser = LinuxMetricsParser()
        let vnstatV1 = """
        {
          "vnstatversion": "1.18",
          "jsonversion": "1",
          "interfaces": [
            {
              "id": "ens3",
              "nick": "ens3",
              "traffic": {
                "days": [
                  { "id": 1, "date": { "year": 2026, "month": 12, "day": 23 }, "rx": 500, "tx": 600 },
                  { "id": 0, "date": { "year": 2026, "month": 12, "day": 24 }, "rx": 1000, "tx": 2000 }
                ],
                "months": [
                  { "id": 0, "date": { "year": 2026, "month": 12 }, "rx": 10000, "tx": 20000 }
                ]
              }
            }
          ]
        }
        """

        let frame = """
        ---TIMESTAMP---
        1700000100000
        ---UPTIME---
        1000.0 2000.0
        ---VNSTAT---
        \(vnstatV1)
        """

        let parsed = try await parser.parseMetricFrame(
            frame,
            timestamp: Date(timeIntervalSince1970: 1_700_000_100),
            latencyMs: nil,
            includeVirtualNetwork: false
        )

        let vnstat = try #require(parsed.snapshot.network.vnstat)
        #expect(vnstat.interfaceName == "ens3")
        #expect(vnstat.todayRxBytes == 1000 * 1024)
        #expect(vnstat.todayTxBytes == 2000 * 1024)
        #expect(vnstat.monthRxBytes == 10000 * 1024)
        #expect(vnstat.monthTxBytes == 20000 * 1024)

        // resetState clears cached vnstat
        await parser.resetState()
        let nextFrame = """
        ---TIMESTAMP---
        1700000102000
        ---UPTIME---
        1002.0 2004.0
        """
        let afterReset = try await parser.parseMetricFrame(
            nextFrame,
            timestamp: Date(timeIntervalSince1970: 1_700_000_102),
            latencyMs: nil,
            includeVirtualNetwork: false
        )
        #expect(afterReset.snapshot.network.vnstat == nil)
    }

    @Test("Handles df -P -k fallback, counter reset/wrap, and zero/negative dt gracefully without NaN or underflow")
    func handlesEdgeCasesSafely() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_700_000_200)

        let frame1 = """
        ---TIMESTAMP---
        1700000200000
        ---UPTIME---
        5000.0 9000.0
        ---STAT---
        cpu  5000 0 2000 10000 500 0 0 0
        ---NETDEV---
          ens3: 9000000 100 0 0 0 0 0 0 8000000 100 0 0 0 0 0 0
        ---DISKSTATS---
         252 0 vda 100 0 5000 10 200 0 6000 20 0 10 10
        ---DF---
        Filesystem     1024-blocks      Used Available Capacity Mounted on
        /dev/vda1         41943040  10485760  31457280      25% /
        tmpfs              2097152      1024   2096128       1% /run
        """

        let first = try await parser.parseMetricFrame(
            frame1,
            timestamp: t1,
            latencyMs: nil,
            includeVirtualNetwork: false
        )
        #expect(first.snapshot.diskMounts.count == 2)
        #expect(first.snapshot.diskMounts[0].totalBytes == 41_943_040 * 1024)
        #expect(first.snapshot.diskMounts[0].isSystemPseudo == false)
        #expect(first.snapshot.diskMounts[1].isSystemPseudo == true)

        // Frame 2: counter reset (lower counters) + non-advancing timestamp
        let frame2 = """
        ---TIMESTAMP---
        1700000200000
        ---UPTIME---
        5000.0 9000.0
        ---STAT---
        cpu  100 0 50 500 10 0 0 0
        ---NETDEV---
          ens3: 1000 1 0 0 0 0 0 0 2000 1 0 0 0 0 0 0
        ---DISKSTATS---
         252 0 vda 10 0 50 1 20 0 60 2 0 1 1
        """

        let second = try await parser.parseMetricFrame(
            frame2,
            timestamp: t1,
            latencyMs: nil,
            includeVirtualNetwork: false
        )
        #expect(second.snapshot.cpu.totalPercent == 0)
        #expect(!second.snapshot.cpu.totalPercent.isNaN)
        let ens3 = try #require(second.snapshot.network.interfaces.first(where: { $0.name == "ens3" }))
        #expect(ens3.rxBytesPerSec == 0)
        #expect(ens3.txBytesPerSec == 0)
        #expect(ens3.sessionRxBytes == 0)
        #expect(second.snapshot.diskIO.readBytesPerSec == 0)
        #expect(second.snapshot.diskIO.writeBytesPerSec == 0)
    }

    @Test("Throws MetricsParserError on empty or unrecognized input")
    func throwsOnMalformedFrames() async {
        let parser = LinuxMetricsParser()
        #expect(throws: MetricsParserError.emptyInput) {
            _ = try parser.parseStaticHeader("   \n  ", sshTargetHost: "example.com")
        }
        #expect(throws: MetricsParserError.missingSections) {
            _ = try parser.parseStaticHeader("random garbage", sshTargetHost: "example.com")
        }
        await #expect(throws: MetricsParserError.emptyInput) {
            _ = try await parser.parseMetricFrame("", timestamp: Date(), latencyMs: nil, includeVirtualNetwork: false)
        }
        await #expect(throws: MetricsParserError.missingSections) {
            _ = try await parser.parseMetricFrame("not a frame", timestamp: Date(), latencyMs: nil, includeVirtualNetwork: false)
        }
    }

    @Test("Parses Docker/Podman containers, merges async CPU/memory stats, caches across ticks, and classifies errors")
    func parsesContainersAndStats() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_700_000_300)
        let t2 = t1.addingTimeInterval(2)
        let t3 = t2.addingTimeInterval(2)

        // Tick 1: containers list emitted, no stats yet
        let frame1 = """
        ---UPTIME---
        1200.0 2400.0
        ---CONTAINERS---
        RUNTIME=docker
        STATUS=ok
        a8f12c9d0e11ffff\tpostgres-primary\tpostgres:16-alpine\trunning\tUp 14 days (healthy)\t0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp
        b4c9031f2a77\t[worker-1]\tghcr.io/acme/worker:1.0\texited\tExited (0) 2 hours ago\t
        """

        let first = try await parser.parseMetricFrame(
            frame1,
            timestamp: t1,
            latencyMs: 12,
            includeVirtualNetwork: false
        )
        let c1 = first.snapshot.containers
        #expect(c1.runtime == .docker)
        #expect(c1.availability == .ok)
        #expect(c1.totalCount == 2)
        #expect(c1.runningCount == 1)
        #expect(c1.stoppedCount == 1)
        #expect(c1.containers[0].id == "a8f12c9d0e11")
        #expect(c1.containers[0].healthBadge == "healthy")
        #expect(c1.containers[0].compactPorts == "5432→5432/tcp")
        #expect(c1.containers[0].cpuPercent == nil)
        #expect(c1.containers[1].name == "worker-1")
        #expect(c1.containers[1].compactPorts == "--")

        // Tick 2: async stats arrive without re-emitting ---CONTAINERS--- (must merge into cached containers!)
        let frame2 = """
        ---UPTIME---
        1202.0 2404.0
        ---CONTAINER_STATS---
        a8f12c9d0e11\t14.25%\t512.5MiB / 16GiB\t3.13%
        b4c9031f2a77\t9.90%\t10MiB / 16GiB\t0.10%
        """

        let second = try await parser.parseMetricFrame(
            frame2,
            timestamp: t2,
            latencyMs: 12,
            includeVirtualNetwork: false
        )
        let c2 = second.snapshot.containers
        #expect(c2.totalCount == 2)
        #expect(c2.containers[0].cpuPercent == 14.25)
        #expect(c2.containers[0].memoryUsedBytes == UInt64((512.5 * 1024 * 1024).rounded()))
        #expect(c2.containers[0].memoryLimitBytes == UInt64(16) * 1024 * 1024 * 1024)
        #expect(c2.containers[0].memoryPercent == 3.13)
        // Exited container must not inherit stale stats
        #expect(c2.containers[1].cpuPercent == nil)
        #expect(c2.containers[1].memoryUsedBytes == nil)

        // Tick 3: permission denied error classification
        let frame3 = """
        ---UPTIME---
        1204.0 2408.0
        ---CONTAINERS---
        RUNTIME=docker
        STATUS=error
        ERR=permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock
        """
        let third = try await parser.parseMetricFrame(
            frame3,
            timestamp: t3,
            latencyMs: 12,
            includeVirtualNetwork: false
        )
        #expect(third.snapshot.containers.runtime == .docker)
        #expect(third.snapshot.containers.availability == .permissionDenied)
        #expect(third.snapshot.containers.containers.isEmpty)
    }

    @Test("Parses Intel SR-IOV iGPU with intel_gpu_top CSV (Render + Video engines, freq, power)")
    func parsesIntelSRIOVWithIntelGpuTop() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_000_200)

        let frame = """
        ---UPTIME---
        5000.0 10000.0
        ---GPU---
        TIME_MS=1735000200000
        DEV\t0000:00:02.0\tcard0\t0x8086\t0x4692\ti915\t7\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730] (rev 0c)
        INTEL_SYSFS\t0000:00:02.0\t1113\t1450\t1450\t2441000\t\t
        IGT_HDR\t0000:00:02.0\tFreq MHz req,Freq MHz act,IRQ /s,RC6 %,Power W gpu,Power W pkg,RCS %,RCS se,RCS wa,BCS %,BCS se,BCS wa,VCS %,VCS se,VCS wa,VECS %,VECS se,VECS wa,CCS %,CCS se,CCS wa
        IGT_ROW\t0000:00:02.0\t1379.31,1112.60,0.00,4.27,2.43,18.45,51.74,0.00,0.00,0.00,0.00,0.00,44.63,0.00,0.00,0.00,0.00,0.00,0.00,0.00,0.00
        """

        let parsed = try await parser.parseMetricFrame(frame, timestamp: t1, latencyMs: 5, includeVirtualNetwork: false)
        let gpus = parsed.snapshot.gpus
        #expect(gpus.hasGPU)
        #expect(gpus.devices.count == 1)

        let dev = gpus.devices[0]
        #expect(dev.id == "0000:00:02.0")
        #expect(dev.name == "Intel UHD Graphics 730")
        #expect(dev.vendor == .intel)
        #expect(dev.kind == .integrated)
        #expect(dev.sriovVFCount == 7)
        #expect(dev.telemetrySource == .intelGpuTop)
        #expect(abs((dev.utilizationPercent ?? 0) - 51.74) < 0.01)
        #expect(dev.engines.count == 2)
        #expect(dev.engines[0].id == "rcs")
        #expect(abs(dev.engines[0].utilizationPercent - 51.74) < 0.01)
        #expect(dev.engines[1].id == "vcs")
        #expect(abs(dev.engines[1].utilizationPercent - 44.63) < 0.01)
        #expect(abs((dev.clockMHz ?? 0) - 1112.60) < 0.01)
        #expect(dev.maxClockMHz == 1450)
        #expect(abs((dev.powerWatts ?? 0) - 2.43) < 0.01)
        #expect(abs((parsed.point.gpuUtilPercent ?? 0) - 51.74) < 0.01)
    }

    @Test("Parses tool-free Intel iGPU via DRM fdinfo deltas and resident shared memory (VM / non-root)")
    func parsesIntelToolFreeDrmFdinfo() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_000_300)
        let t2 = t1.addingTimeInterval(1.0)

        let frame1 = """
        ---UPTIME---
        100.0 200.0
        ---GPU---
        TIME_MS=100000
        DEV\t0000:01:00.0\tcard1\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730] (rev 0c)
        INTEL_SYSFS\t0000:01:00.0\t\t\t\t\t\t
        FDINFO\t0000:01:00.0\t45\t300000000\t100000000\t0\t0\t0\t414187520
        """

        let frame2 = """
        ---UPTIME---
        101.0 202.0
        ---GPU---
        TIME_MS=101000
        DEV\t0000:01:00.0\tcard1\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730] (rev 0c)
        INTEL_SYSFS\t0000:01:00.0\t\t\t\t\t\t
        FDINFO\t0000:01:00.0\t45\t1000000000\t450000000\t0\t0\t0\t414187520
        """

        _ = try await parser.parseMetricFrame(frame1, timestamp: t1, latencyMs: 3, includeVirtualNetwork: false)
        let second = try await parser.parseMetricFrame(frame2, timestamp: t2, latencyMs: 3, includeVirtualNetwork: false)

        let dev = try #require(second.snapshot.gpus.devices.first)
        #expect(dev.vendor == .intel)
        #expect(dev.kind == .integrated)
        #expect(dev.telemetrySource == .drmFdinfo)
        // delta render = 700ms / 1000ms = 70%, delta video = 350ms / 1000ms = 35%
        #expect(abs((dev.utilizationPercent ?? 0) - 70.0) < 0.05)
        #expect(dev.engines.count == 2)
        #expect(abs(dev.engines[0].utilizationPercent - 70.0) < 0.05)
        #expect(abs(dev.engines[1].utilizationPercent - 35.0) < 0.05)
        #expect(dev.memoryUsedBytes == UInt64(414_187_520))
        #expect(dev.memoryIsShared == true)
    }

    @Test("Falls back to tool-free Intel rc6_residency_ms when intel_gpu_top is absent")
    func parsesIntelToolFreeRc6Fallback() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_000_400)
        let t2 = t1.addingTimeInterval(2.0)

        let frame1 = """
        ---UPTIME---
        200.0 400.0
        ---GPU---
        TIME_MS=200000
        DEV\t0000:00:02.0\tcard0\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730]
        INTEL_SYSFS\t0000:00:02.0\t900\t1450\t1450\t10000\t\t
        """

        let frame2 = """
        ---UPTIME---
        202.0 404.0
        ---GPU---
        TIME_MS=202000
        DEV\t0000:00:02.0\tcard0\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730]
        INTEL_SYSFS\t0000:00:02.0\t1100\t1450\t1450\t10800\t\t
        """

        _ = try await parser.parseMetricFrame(frame1, timestamp: t1, latencyMs: 4, includeVirtualNetwork: false)
        let second = try await parser.parseMetricFrame(frame2, timestamp: t2, latencyMs: 4, includeVirtualNetwork: false)

        let dev = try #require(second.snapshot.gpus.devices.first)
        #expect(dev.telemetrySource == .intelRc6)
        // dt = 2000ms, d_rc6 = 800ms -> idle = 40% -> busy = 60%
        #expect(abs((dev.utilizationPercent ?? 0) - 60.0) < 0.05)
        #expect(dev.clockMHz == 1100)
        #expect(dev.maxClockMHz == 1450)
    }

    @Test("Parses AMD APU iGPU sysfs and NVIDIA dGPU nvidia-smi with PCI deduplication")
    func parsesAmdAndNvidiaGPUs() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_000_500)

        let frame = """
        ---UPTIME---
        300.0 600.0
        ---GPU---
        TIME_MS=300000
        DEV\t0000:0a:00.0\tcard0\t0x1002\t0x15bf\tamdgpu\t0\tAdvanced Micro Devices, Inc. [AMD/ATI] Phoenix1 (rev c5)
        AMD_SYSFS\t0000:0a:00.0\t38\t268435456\t536870912\t1073741824\t8589934592\t52000\t14500000\t1800
        DEV\t0000:01:00.0\tcard1\t0x10de\t0x24c9\tnvidia\t0\tNVIDIA Corporation GA104 [GeForce RTX 3060 Ti] (rev a1)
        NVIDIA\t0\t00000000:01:00.0\tNVIDIA GeForce RTX 3060 Ti\t82\t4096\t8192\t64\t145.5\t1770\t2100
        """

        let parsed = try await parser.parseMetricFrame(frame, timestamp: t1, latencyMs: 6, includeVirtualNetwork: false)
        #expect(parsed.snapshot.gpus.devices.count == 2)

        let amd = parsed.snapshot.gpus.devices[0]
        #expect(amd.vendor == .amd)
        #expect(amd.kind == .integrated)
        #expect(amd.telemetrySource == .amdSysfs)
        #expect(amd.utilizationPercent == 38)
        #expect(amd.memoryUsedBytes == UInt64(268_435_456))
        #expect(amd.memoryTotalBytes == UInt64(536_870_912))
        #expect(amd.temperatureCelsius == 52.0)
        #expect(abs((amd.powerWatts ?? 0) - 14.5) < 0.01)
        #expect(amd.clockMHz == 1800)

        let nv = parsed.snapshot.gpus.devices[1]
        #expect(nv.vendor == .nvidia)
        #expect(nv.kind == .discrete)
        #expect(nv.telemetrySource == .nvidiaSmi)
        #expect(nv.id == "0000:01:00.0")
        #expect(nv.utilizationPercent == 82)
        #expect(nv.memoryUsedBytes == UInt64(4096) * 1024 * 1024)
        #expect(nv.memoryTotalBytes == UInt64(8192) * 1024 * 1024)
        #expect(nv.temperatureCelsius == 64)
        #expect(nv.powerWatts == 145.5)
        #expect(nv.clockMHz == 1770)
        #expect(nv.maxClockMHz == 2100)
    }
}

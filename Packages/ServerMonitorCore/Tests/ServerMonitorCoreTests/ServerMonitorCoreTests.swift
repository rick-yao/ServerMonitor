import CryptoKit
import Foundation
import Testing
@testable import ServerMonitorCore

@Suite("ServerMonitorCore Standalone Contract Tests")
struct ServerMonitorCoreTests {
    @Test("RingBuffer maintains fixed capacity, wrapped ordering, and time-window binary search")
    func ringBufferContract() {
        var buf = RingBuffer<Int>(capacity: 3)
        buf.append(contentsOf: [1, 2, 3, 4, 5])
        #expect(buf.count == 3)
        #expect(buf.elements == [3, 4, 5])
        #expect(buf.suffix(2) == [4, 5])

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var ts = RingBuffer<TimeSeriesPoint>(capacity: 4)
        for i in 0..<6 {
            ts.append(TimeSeriesPoint(
                timestamp: base.addingTimeInterval(Double(i) * 10),
                cpuTotal: Double(i), cpuUser: 0, cpuSystem: 0, cpuIowait: 0, load1: 0,
                memUsedPercent: 0, memCachedPercent: 0, swapUsedPercent: 0,
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0
            ))
        }
        let recent = ts.suffix(within: 15, relativeTo: base.addingTimeInterval(50))
        #expect(recent.map(\.cpuTotal) == [4, 5])
    }

    @Test("MetricFormatters formats sizes, speeds, percentages, uptime, and handles NaN safely")
    func formattersContract() {
        #expect(formatBytes(UInt64(1024 * 1024)) == "1.00 MB")
        #expect(formatBytes(Double.nan) == "0 B")
        #expect(formatSpeed(125_000_000, unit: .bitsPerSec) == "1.0 Gbps")
        #expect(MetricFormatters.formatPercent(120, clampTo100: true) == "100.0%")
        #expect(formatUptime(90060) == "1 天 1 小时 1 分")
        #expect(MetricFormatters.formatLoadAverage(0.42, 0.38, 0.31) == "0.42 / 0.38 / 0.31")
        #expect(formatTemperature(48.6) == "49°C")
        #expect(formatTemperature(48.6, decimals: 1) == "48.6°C")
        #expect(formatTemperature(nil) == "--")
        #expect(formatTemperature(Double.nan) == "--")
    }

    @Test("StreamFrameAccumulator extracts split static & metric blocks across chunk boundaries")
    func streamFrameAccumulatorContract() {
        var acc = StreamFrameAccumulator()
        let raw = "banner\n===SM_STATIC_START===\nHOST=box1\n===SM_STATIC_END===\n===SM_FRAME_START===\n---UPTIME---\n10 20\n===SM_FRAME_END===\n"
        let bytes = Array(raw.utf8)
        var extracted: [StreamFrameAccumulator.ExtractedFrame] = []
        for idx in stride(from: 0, to: bytes.count, by: 7) {
            let chunk = Data(bytes[idx..<min(bytes.count, idx + 7)])
            extracted.append(contentsOf: acc.append(chunk))
        }
        #expect(extracted == [
            .staticBlock("HOST=box1"),
            .metricBlock("---UPTIME---\n10 20")
        ])
    }

    @Test("RemoteCollectorScriptProvider + LinuxMetricsParser end-to-end static & frame parsing")
    func collectorAndParserContract() async throws {
        let provider = RemoteCollectorScriptProvider()
        let script = provider.makeCollectorScript(intervalSeconds: 2, includeProcesses: true)
        #expect(script.contains(provider.staticBeginMarker))
        #expect(script.contains(provider.frameBeginMarker))

        let parser = LinuxMetricsParser()
        let staticBlock = """
        ---HOSTNAME---
        prod-node-1
        ---OS_RELEASE---
        NAME="Ubuntu"
        VERSION="24.04.1 LTS"
        PRETTY_NAME="Ubuntu 24.04.1 LTS"
        ---UNAME---
        6.8.0-generic
        x86_64
        ---CPUINFO---
        model_name=AMD EPYC 7763
        physical_cores=8
        logical_cores=16
        ---IPS---
        10.0.0.10
        ---VNSTAT_CHECK---
        0
        """
        let info = try parser.parseStaticHeader(staticBlock, sshTargetHost: "10.0.0.10")
        #expect(info.hostname == "prod-node-1")
        #expect(info.logicalCores == 16)

        let t1 = Date(timeIntervalSince1970: 1_735_000_000)
        let f1 = """
        ---UPTIME---
        12345.0 24690.0
        ---LOADAVG---
        0.50 0.40 0.30 1/200 999
        ---MEMINFO---
        MemTotal:       16000000 kB
        MemAvailable:    8000000 kB
        """
        let parsed = try await parser.parseMetricFrame(f1, timestamp: t1, latencyMs: 12.5, includeVirtualNetwork: false)
        #expect(parsed.snapshot.uptimeSeconds == 12345.0)
        #expect(parsed.snapshot.memory.totalBytes == UInt64(16_000_000) * 1024)
        #expect(parsed.snapshot.latencyMs == 12.5)
    }

    @Test("OpenSSHEd25519Encoder + AppEncryptedVault round-trips keys and passwords without plaintext")
    func cryptoKitKeyAndVaultContract() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation
        let line = OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pub, comment: "servermonitor@iOS")
        let fp = OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pub)
        let pem = OpenSSHEd25519Encoder.encodeOpenSSHPrivateKeyPEM(
            privateSeed32: key.rawRepresentation,
            publicKeyRaw: pub,
            comment: "servermonitor@iOS"
        )
        #expect(line.hasPrefix("ssh-ed25519 "))
        #expect(fp.hasPrefix("SHA256:"))
        #expect(pem.contains("-----BEGIN OPENSSH PRIVATE KEY-----"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("core-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let vault = AppEncryptedVault(directoryURL: tmp)
        let secret = Data("top-secret-key-material".utf8)
        try vault.writeEncrypted(secret, named: "secret.enc")
        let rawOnDisk = try Data(contentsOf: tmp.appendingPathComponent("secret.enc"))
        #expect(rawOnDisk.range(of: secret) == nil)
        #expect(try vault.readDecrypted(named: "secret.enc") == secret)
    }

    @MainActor
    @Test("MonitorStore CRUD, demo fixtures, managed SSH key lifecycle, and server persistence")
    func monitorStoreContract() throws {
        let suiteName = "test.core.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configStore = StubServerConfigStore()
        let keyMgr = StubManagedSSHKeyManager()
        let services = MonitorServices(
            configStore: configStore,
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory(),
            managedSSHKeyManager: keyMgr
        )
        let store = MonitorStore(
            services: services,
            settings: AppSettings(defaults: defaults, launchArguments: ["Test"])
        )
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        let keyInfo = try #require(store.ensureManagedSSHKey(comment: "servermonitor@iPhone"))
        #expect(keyInfo.installCommand.contains("~/.ssh/authorized_keys"))

        let s1 = ServerConfig(name: "Edge-1", group: "Prod", host: "10.0.0.1", authMethod: .managedKey)
        store.addServer(s1)
        #expect(store.servers.count == 1)
        #expect(try configStore.loadServers().count == 1)
    }

    @Test("RemoteMetricsParser parses remote macOS (Darwin) static header, CPU pct, memory, network, disk, and Apple GPU frames")
    func remoteMacOSSyntheticParsingContract() async throws {
        let parser = RemoteMetricsParser()
        let staticBlock = """
        ---HOSTNAME---
        Ricks-MacBook-Pro
        ---OS_RELEASE---
        NAME="macOS"
        VERSION_ID="27.2"
        ---UNAME---
        Darwin 26.2.0
        arm64
        ---CPUINFO---
        model_name=Apple M1
        physical_cores=8
        logical_cores=8
        ---IPS---
        192.168.31.100
        ---VNSTAT_CHECK---
        0
        ---CONTAINER_RT---
        docker
        """
        let info = try parser.parseStaticHeader(staticBlock, sshTargetHost: "192.168.31.100")
        #expect(info.hostname == "Ricks-MacBook-Pro")
        #expect(info.osName == "macOS")
        #expect(info.osVersion == "27.2")
        #expect(info.osDisplayString == "macOS 27.2")
        #expect(info.kernelVersion == "Darwin 26.2.0")
        #expect(info.architecture == "arm64")
        #expect(info.cpuModel == "Apple M1")
        #expect(info.physicalCores == 8)
        #expect(info.logicalCores == 8)
        #expect(info.interfaceIPs == ["192.168.31.100"])
        #expect(info.containerRuntime == .docker)

        let t1 = Date(timeIntervalSince1970: 1_798_200_000)
        let f1 = """
        ---TIMESTAMP---
        1798200000000
        ---UPTIME---
        86400
        ---LOADAVG---
        2.10 1.85 1.50
        ---STAT---
        cpu_pct 14 6 80
        ---MEMINFO---
        MemTotal: 17179869184 B
        MemAvailable: 6442450944 B
        Cached: 3221225472 B
        Buffers: 0 B
        SwapTotal: 1073741824 B
        SwapFree: 805306368 B
        ---NETDEV---
        lo0: 1000000 0 0 0 0 0 0 0 1000000 0 0 0 0 0 0 0
        utun0: 50000 0 0 0 0 0 0 0 50000 0 0 0 0 0 0 0
        awdl0: 20000 0 0 0 0 0 0 0 20000 0 0 0 0 0 0 0
        en0: 10000000 0 0 0 0 0 0 0 5000000 0 0 0 0 0 0 0
        ---DISKSTATS---
        0 0 macdisk 0 0 2000 0 0 0 1000 0 0 0 0
        ---DF---
        Filesystem Type 1024-blocks Used Available Capacity Mounted on
        /dev/disk3s3s1 apfs 482797652 170808960 311988692 35% /
        devfs devfs 203 203 0 100% /dev
        /dev/disk3s4 apfs 482797652 9627900 311988692 3% /System/Volumes/Preboot
        ---PROCS---
        PROCS_TOTAL=412
        THREADS_TOTAL=412
        649 1 28.5 0.6 _windowserver WindowServer
        ---GPU---
        TIME_MS=1798200000000
        DARWIN_GPU\t0\tApple M1\t19\t18\t12\t400080896\t3157295104\t\t\t
        """
        let p1 = try await parser.parseMetricFrame(f1, timestamp: t1, latencyMs: 4.2, includeVirtualNetwork: false)
        #expect(p1.snapshot.cpu.userPercent == 14)
        #expect(p1.snapshot.cpu.systemPercent == 6)
        #expect(p1.snapshot.cpu.idlePercent == 80)
        #expect(p1.snapshot.cpu.totalPercent == 20)
        #expect(p1.snapshot.cpu.load1 == 2.10)
        #expect(p1.snapshot.memory.totalBytes == 17_179_869_184)
        #expect(p1.snapshot.memory.usedBytes == 10_737_418_240)
        #expect(p1.snapshot.memory.swapUsedBytes == 268_435_456)
        #expect(p1.snapshot.gpus.hasGPU == true)
        let gpu = try #require(p1.snapshot.gpus.devices.first)
        #expect(gpu.name == "Apple M1")
        #expect(gpu.vendor == .apple)
        #expect(gpu.kind == .integrated)
        #expect(gpu.utilizationPercent == 19)
        #expect(gpu.engines.count == 2)
        #expect(gpu.memoryUsedBytes == 400_080_896)
        #expect(gpu.memoryIsShared == true)
        #expect(gpu.telemetrySource == .iokit)
        #expect(p1.snapshot.filteredDiskMounts(showAll: false).map(\.mountPoint) == ["/"])
        #expect(p1.snapshot.topProcesses.first?.command == "WindowServer")

        // Verify virtual interface classification for macOS NICs
        #expect(LinuxMetricsParser.isVirtualInterface("lo0") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("utun3") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("awdl0") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("llw0") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("bridge0") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("ap1") == true)
        #expect(LinuxMetricsParser.isVirtualInterface("en0") == false)
        #expect(LinuxMetricsParser.isVirtualInterface("eth0") == false)

        // Frame 2 (+2s) verifies network & disk rate deltas
        let t2 = t1.addingTimeInterval(2)
        let f2 = """
        ---TIMESTAMP---
        1798200002000
        ---UPTIME---
        86402
        ---LOADAVG---
        2.20 1.90 1.52
        ---STAT---
        cpu_pct 25 10 65
        ---MEMINFO---
        MemTotal: 17179869184 B
        MemAvailable: 6442450944 B
        Cached: 3221225472 B
        Buffers: 0 B
        SwapTotal: 1073741824 B
        SwapFree: 805306368 B
        ---NETDEV---
        lo0: 1020000 0 0 0 0 0 0 0 1020000 0 0 0 0 0 0 0
        utun0: 60000 0 0 0 0 0 0 0 60000 0 0 0 0 0 0 0
        en0: 10200000 0 0 0 0 0 0 0 5100000 0 0 0 0 0 0 0
        ---DISKSTATS---
        0 0 macdisk 0 0 4000 0 0 0 2000 0 0 0 0
        """
        let p2 = try await parser.parseMetricFrame(f2, timestamp: t2, latencyMs: 3.5, includeVirtualNetwork: false)
        #expect(p2.snapshot.cpu.totalPercent == 35)
        // en0 only (lo0/utun0 excluded): dRx = 200,000 / 2s = 100,000 B/s; dTx = 100,000 / 2s = 50,000 B/s
        #expect(p2.snapshot.network.totalRxBytesPerSec(includeVirtual: false) == 100_000)
        #expect(p2.snapshot.network.totalTxBytesPerSec(includeVirtual: false) == 50_000)
        // macdisk: dRead = 2000 sectors * 512 / 2s = 512,000 B/s; dWrite = 1000 * 512 / 2s = 256,000 B/s
        #expect(p2.snapshot.diskIO.readBytesPerSec == 512_000)
        #expect(p2.snapshot.diskIO.writeBytesPerSec == 256_000)
        // Cached disk mounts carried forward from f1
        #expect(p2.snapshot.filteredDiskMounts(showAll: false).map(\.mountPoint) == ["/"])
    }

    #if os(macOS)
    @Test("RemoteCollectorScriptProvider executes live on macOS Darwin shell and streams valid frames")
    func remoteMacOSLiveScriptContract() async throws {
        let provider = RemoteCollectorScriptProvider()
        let script = provider.makeCollectorScript(intervalSeconds: 1, includeProcesses: true)
        let parser = RemoteMetricsParser()
        var accumulator = StreamFrameAccumulator(
            staticBeginMarker: provider.staticBeginMarker,
            staticEndMarker: provider.staticEndMarker,
            frameBeginMarker: provider.frameBeginMarker,
            frameEndMarker: provider.frameEndMarker
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-s"]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
        }
        stdinPipe.fileHandleForWriting.write(Data(script.utf8))
        try stdinPipe.fileHandleForWriting.close()

        var staticInfo: StaticSystemInfo?
        var frames: [ParsedMetricFrame] = []
        let deadline = Date().addingTimeInterval(6.0)

        while frames.count < 2 && Date() < deadline {
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            for extracted in accumulator.append(chunk) {
                switch extracted {
                case .staticBlock(let raw):
                    staticInfo = try parser.parseStaticHeader(raw, sshTargetHost: "127.0.0.1")
                case .metricBlock(let raw):
                    let parsed = try await parser.parseMetricFrame(
                        raw,
                        timestamp: Date(),
                        latencyMs: 1.0,
                        includeVirtualNetwork: false
                    )
                    frames.append(parsed)
                }
            }
        }
        proc.terminate()

        let info = try #require(staticInfo)
        #expect(!info.hostname.isEmpty)
        #expect(info.osName == "macOS")
        #expect(info.kernelVersion.hasPrefix("Darwin"))
        #expect(info.logicalCores >= 1)

        #expect(frames.count >= 2)
        let latest = try #require(frames.last)
        #expect(latest.snapshot.uptimeSeconds > 0)
        #expect(latest.snapshot.memory.totalBytes > 0)
        #expect(latest.snapshot.memory.usedBytes > 0)
        #expect(latest.snapshot.cpu.totalPercent >= 0 && latest.snapshot.cpu.totalPercent <= 100)
        #expect(!latest.snapshot.network.interfaces.isEmpty)
        #expect(latest.snapshot.filteredDiskMounts(showAll: false).contains(where: { $0.mountPoint == "/" }))
        #expect(!latest.snapshot.topProcesses.isEmpty)
        #expect(latest.snapshot.topProcesses.count <= 20)
    }

    @Test("Linux collector uses zero-ps /proc delta awk with self-exclusion and accurate CPU math")
    func linuxZeroPsProcDeltaCollectorContract() async throws {
        let provider = RemoteCollectorScriptProvider()
        let script = provider.makeCollectorScript(intervalSeconds: 2, includeProcesses: true)

        // Verify Linux branch does not invoke `ps -eo` and cleans up its process state file
        #expect(!script.contains("ps -eo"))
        #expect(script.contains("/proc/[0-9]*"))
        #expect(script.contains("rm -f \"$PROC_STATE_FILE\" \"${PROC_STATE_FILE}.tmp\""))

        // Extract the exact awk program embedded in the Linux process block and execute it
        // against a synthetic /proc root across two ticks to verify real-time delta math.
        let startMarker = "printf '%s\\n' /proc/[0-9]* | awk"
        let startRange = try #require(script.range(of: startMarker))
        let afterStart = script[startRange.upperBound...]
        let firstQuote = try #require(afterStart.range(of: " '"))
        let endQuote = try #require(afterStart.range(of: "' 2>/dev/null || true"))
        let rawAwk = String(afterStart[firstQuote.upperBound..<endQuote.lowerBound])

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm-proc-test-\(UUID().uuidString)", isDirectory: true)
        let procDir = tmpDir.appendingPathComponent("proc", isDirectory: true)
        try FileManager.default.createDirectory(at: procDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let passwdURL = tmpDir.appendingPathComponent("passwd")
        try "root:x:0:0:root:/root:/bin/bash\npostgres:x:101:101:PostgreSQL:/var/lib/postgresql:/bin/bash\n"
            .write(to: passwdURL, atomically: true, encoding: .utf8)

        // Helper to write a synthetic /proc/<pid>/{stat,status}
        func writeProc(
            pid: Int,
            comm: String,
            ppid: Int,
            utime: Int,
            stime: Int,
            nlwp: Int,
            starttime: Int,
            rssPages: Int,
            uid: Int
        ) throws {
            let dir = procDir.appendingPathComponent("\(pid)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Fields after (comm): state(3) ppid(4) pgrp(5) sess(6) tty(7) tpgid(8) flags(9)
            // minflt(10) cminflt(11) majflt(12) cmajflt(13) utime(14) stime(15) cutime(16) cstime(17)
            // prio(18) nice(19) nlwp(20) itreal(21) starttime(22) vsize(23) rss(24)
            let stat = "\(pid) (\(comm)) S \(ppid) 1 1 0 -1 4194304 0 0 0 0 \(utime) \(stime) 0 0 20 0 \(nlwp) 0 \(starttime) 0 \(rssPages)\n"
            try stat.write(to: dir.appendingPathComponent("stat"), atomically: true, encoding: .utf8)
            let status = "Name:\t\(comm)\nUid:\t\(uid)\t\(uid)\t\(uid)\t\(uid)\n"
            try status.write(to: dir.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        }

        // Write /proc/self/stat (simulate awk PID 9001, ppid 9000)
        let selfDir = procDir.appendingPathComponent("self", isDirectory: true)
        try FileManager.default.createDirectory(at: selfDir, withIntermediateDirectories: true)
        try "9001 (awk) R 9000 9000 9000 0 -1 0 0 0 0 0 5 5 0 0 20 0 1 0 99999 0 100\n"
            .write(to: selfDir.appendingPathComponent("stat"), atomically: true, encoding: .utf8)

        // Rewrite hardcoded /proc and /etc/passwd paths in awk program to point to tmpDir
        let escapedProc = procDir.path.replacingOccurrences(of: "/", with: "\\/")
        let patchedAwk = rawAwk
            .replacingOccurrences(of: "/etc/passwd", with: passwdURL.path)
            .replacingOccurrences(of: "^\\/proc\\/", with: "^\(escapedProc)\\/")
            .replacingOccurrences(of: "\"/proc/", with: "\"\(procDir.path)/")

        let stateFile = tmpDir.appendingPathComponent("procs.state").path
        let stateTmp = stateFile + ".tmp"

        func runAwkTick(pids: [Int], totalCpuJiffies: Int, uptimeSec: Int) throws -> String {
            try "\(uptimeSec).00 \(uptimeSec * 4).00\n"
                .write(to: procDir.appendingPathComponent("uptime"), atomically: true, encoding: .utf8)
            try "cpu  \(totalCpuJiffies) 0 0 0 0 0 0 0 0 0\n"
                .write(to: procDir.appendingPathComponent("stat"), atomically: true, encoding: .utf8)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
            proc.arguments = [
                "-v", "self_sh=8000",
                "-v", "ncpu=4",
                "-v", "psize=4096",
                "-v", "memkb=1048576", // 1 GiB
                "-v", "clktck=100",
                "-v", "state_in=\(stateFile)",
                "-v", "state_out=\(stateTmp)",
                patchedAwk
            ]
            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let inputLines = pids.map { "\(procDir.path)/\($0)" }.joined(separator: "\n") + "\n"
            inPipe.fileHandleForWriting.write(Data(inputLines.utf8))
            try inPipe.fileHandleForWriting.close()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let errText = String(data: errData, encoding: .utf8) ?? ""
            #expect(proc.terminationStatus == 0, "awk failed: \(errText)")
            if FileManager.default.fileExists(atPath: stateTmp) {
                try? FileManager.default.removeItem(atPath: stateFile)
                try FileManager.default.moveItem(atPath: stateTmp, toPath: stateFile)
            }
            return String(data: outData, encoding: .utf8) ?? ""
        }

        // Tick 1: 4 cores, uptime 1000s (100000 ticks), total jiffies = 400000
        try writeProc(pid: 100, comm: "postgres", ppid: 1, utime: 1000, stime: 200, nlwp: 8, starttime: 1000, rssPages: 26214, uid: 101)
        try writeProc(pid: 200, comm: "Web (Worker) 1", ppid: 1, utime: 500, stime: 100, nlwp: 4, starttime: 2000, rssPages: 13107, uid: 9999)
        // Collector shell (8000), its child (8001), subshell (9000), and awk (9001) must ALL be excluded!
        try writeProc(pid: 8000, comm: "sh", ppid: 1, utime: 10, stime: 10, nlwp: 1, starttime: 99990, rssPages: 100, uid: 0)
        try writeProc(pid: 8001, comm: "ps", ppid: 8000, utime: 50, stime: 50, nlwp: 1, starttime: 99999, rssPages: 100, uid: 0)
        try writeProc(pid: 9000, comm: "sh", ppid: 8000, utime: 5, stime: 5, nlwp: 1, starttime: 99999, rssPages: 100, uid: 0)
        try writeProc(pid: 9001, comm: "awk", ppid: 9000, utime: 50, stime: 50, nlwp: 1, starttime: 99999, rssPages: 100, uid: 0)

        let out1 = try runAwkTick(pids: [100, 200, 8000, 8001, 9000, 9001], totalCpuJiffies: 400_000, uptimeSec: 1000)
        #expect(out1.contains("PROCS_TOTAL=2"))
        #expect(out1.contains("THREADS_TOTAL=12"))
        #expect(!out1.contains("8000 "))
        #expect(!out1.contains("8001 "))
        #expect(!out1.contains("9001 "))

        // Tick 2 (+2s across 4 cores => dt_tot = 800 jiffies):
        // - PID 100 burns 200 ticks (1 full core) => 100.0%
        // - PID 200 burns 0 ticks => 0.0%
        // - PID 300 newly spawned short-lived command burns 5 ticks => (5/800)*4*100 = 2.5% (NOT 100%!)
        try writeProc(pid: 100, comm: "postgres", ppid: 1, utime: 1150, stime: 250, nlwp: 8, starttime: 1000, rssPages: 26214, uid: 101)
        try writeProc(pid: 200, comm: "Web (Worker) 1", ppid: 1, utime: 500, stime: 100, nlwp: 4, starttime: 2000, rssPages: 13107, uid: 9999)
        try writeProc(pid: 300, comm: "shortcmd", ppid: 1, utime: 3, stime: 2, nlwp: 1, starttime: 100190, rssPages: 512, uid: 0)

        let out2 = try runAwkTick(pids: [100, 200, 300, 8000, 8001, 9000, 9001], totalCpuJiffies: 400_800, uptimeSec: 1002)

        // Feed exact output through LinuxMetricsParser to validate wire format compatibility
        let parser = LinuxMetricsParser()
        let frameRaw = """
        ---UPTIME---
        1002.00 4008.00
        ---PROCS---
        \(out2)
        """
        let parsed = try await parser.parseMetricFrame(
            frameRaw,
            timestamp: Date(timeIntervalSince1970: 1_750_000_000),
            latencyMs: 5.0,
            includeVirtualNetwork: false
        )
        let snap = parsed.snapshot
        #expect(snap.processSummary.totalProcesses == 3)
        #expect(snap.processSummary.totalThreads == 13)
        #expect(snap.topProcesses.count == 3)
        // Top 1: postgres at 100.0% CPU, ~10.0% MEM, user "postgres"
        #expect(snap.topProcesses[0].pid == 100)
        #expect(snap.topProcesses[0].command == "postgres")
        #expect(snap.topProcesses[0].user == "postgres")
        #expect(snap.topProcesses[0].threadCount == 8)
        #expect(abs(snap.topProcesses[0].cpuPercent - 100.0) < 0.05)
        #expect(abs(snap.topProcesses[0].memoryPercent - 10.0) < 0.15)
        // Top 2: shortcmd at 2.5% CPU (not 100%!), user "root"
        #expect(snap.topProcesses[1].pid == 300)
        #expect(snap.topProcesses[1].user == "root")
        #expect(abs(snap.topProcesses[1].cpuPercent - 2.5) < 0.05)
        // Top 3: Web (Worker) 1 preserves spaces & nested parens, numeric UID fallback "9999"
        #expect(snap.topProcesses[2].pid == 200)
        #expect(snap.topProcesses[2].command == "Web (Worker) 1")
        #expect(snap.topProcesses[2].user == "9999")
        #expect(abs(snap.topProcesses[2].cpuPercent - 0.0) < 0.05)
    }

    @Test("LocalMacMonitorSession in ServerMonitorCore collects static info and live telemetry")
    func localMacMonitorSessionContract() async throws {
        let info = LocalMacMonitorSession.collectStaticInfo()
        #expect(info.osName == "macOS")
        #expect(info.logicalCores >= 1)

        let session = LocalMacMonitorSession(initialInterval: .oneSecond, includeProcesses: true)
        await session.start()
        defer { session.terminateImmediately() }

        var gotFrame = false
        for await event in session.events {
            if case .metricFrame(let frame) = event {
                #expect(frame.snapshot.memory.totalBytes > 0)
                #expect(frame.snapshot.processSummary.totalProcesses > 0)
                #expect(!frame.snapshot.topProcesses.isEmpty)
                #expect(frame.snapshot.topProcesses.count <= 20)
                if frame.snapshot.thermal.hasTemperature {
                    let primary = frame.snapshot.thermal.primaryCelsius ?? 0
                    #expect(primary >= 5.0 && primary <= 125.0)
                    #expect(!frame.snapshot.thermal.sensors.isEmpty)
                }
                gotFrame = true
                break
            }
        }
        await session.stop()
        #expect(gotFrame)
    }

    @Test("LinuxMetricsParser parses Linux hwmon, thermal_zone fallback, GPU temp merge, and Darwin thermal frames")
    func thermalParsingContract() async throws {
        let provider = RemoteCollectorScriptProvider()
        let script = provider.makeCollectorScript(intervalSeconds: 2, includeProcesses: false)
        #expect(script.contains(CollectorFrameMarkers.thermal))

        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_750_000_100)
        let linuxFrame = """
        ---UPTIME---
        3600.0 7200.0
        ---MEMINFO---
        MemTotal: 16000000 kB
        MemAvailable: 8000000 kB
        ---GPU---
        TIME_MS=1750000100000
        NVIDIA\t0\t0000:01:00.0\tNVIDIA GeForce RTX 4090\t42\t4096\t24576\t64\t180.5\t2520\t2700
        ---THERMAL---
        HWMON\tcoretemp\tPackage id 0\t54000\t100000
        HWMON\tcoretemp\tCore 0\t51000\t100000
        HWMON\tcoretemp\tCore 1\t52000\t100000
        HWMON\tnvme\tComposite\t41500\t84850
        HWMON\tnvme\tSensor 1\t42000\t84850
        HWMON\tacpitz\t\t38000\t105000
        HWMON\tbogus\tbad\t-273000\t
        HWMON\tbogus2\tzero\t0\t
        TZ\tx86_pkg_temp\t55000
        TZ\tacpitz\t39000
        """

        let parsed = try await parser.parseMetricFrame(
            linuxFrame,
            timestamp: t1,
            latencyMs: 10.0,
            includeVirtualNetwork: false
        )
        let thermal = parsed.snapshot.thermal
        #expect(thermal.hasTemperature)
        #expect(thermal.cpuCelsius == 54.0)
        #expect(thermal.gpuCelsius == 64.0)
        #expect(thermal.systemCelsius == 38.0)
        #expect(thermal.primaryCelsius == 54.0)
        #expect(thermal.maxCelsius == 64.0)
        #expect(parsed.point.cpuTempCelsius == 54.0)
        // Individual Core 0/1, NVMe Sensor 1, bogus sensors, and duplicate TZ zones must be filtered/deduped
        #expect(thermal.sensors.count == 4)
        #expect(thermal.sensors.map(\.category) == [.cpu, .gpu, .motherboard, .disk])
        let diskTemp = thermal.sensors.first(where: { $0.category == .disk })?.celsius
        #expect(diskTemp == 41.5)

        // Thermal-zone-only ARM SBC frame (e.g. Raspberry Pi)
        let armFrame = """
        ---UPTIME---
        3602.0 7204.0
        ---THERMAL---
        TZ\tcpu-thermal\t49250
        """
        let armParsed = try await parser.parseMetricFrame(
            armFrame,
            timestamp: t1.addingTimeInterval(2),
            latencyMs: 8.0,
            includeVirtualNetwork: false
        )
        #expect(armParsed.snapshot.thermal.cpuCelsius == 49.25)
        #expect(armParsed.snapshot.thermal.primaryCelsius == 49.25)

        // Remote macOS Darwin thermal frame (smctemp / osx-cpu-temp + AppleSmartBattery)
        let darwinFrame = """
        ---UPTIME---
        3604.0 7208.0
        ---THERMAL---
        DARWIN\tCPU\t51.4°C
        DARWIN\tGPU\t44.2 C
        DARWIN_BAT\t3125
        """
        let darwinParsed = try await parser.parseMetricFrame(
            darwinFrame,
            timestamp: t1.addingTimeInterval(4),
            latencyMs: 6.0,
            includeVirtualNetwork: false
        )
        #expect(darwinParsed.snapshot.thermal.cpuCelsius == 51.4)
        #expect(darwinParsed.snapshot.thermal.gpuCelsius == 44.2)
        let batteryTemp = darwinParsed.snapshot.thermal.sensors.first(where: { $0.category == .battery })?.celsius
        #expect(batteryTemp != nil)
        #expect(abs((batteryTemp ?? 0) - 31.25) < 0.01)

        // Cloud VM with no thermal section -> cleanly empty
        let vmFrame = """
        ---UPTIME---
        3606.0 7212.0
        """
        let vmParsed = try await parser.parseMetricFrame(
            vmFrame,
            timestamp: t1.addingTimeInterval(6),
            latencyMs: 5.0,
            includeVirtualNetwork: false
        )
        #expect(!vmParsed.snapshot.thermal.hasTemperature)
        #expect(vmParsed.snapshot.thermal.primaryCelsius == nil)
        #expect(vmParsed.point.cpuTempCelsius == nil)
    }
    #endif

    @Test("ContainerCommandBuilder validates container IDs against shell injection and parses PS rows")
    func containerCommandBuilderSecurityContract() throws {
        // Valid container IDs and names
        #expect(try ContainerCommandBuilder.validateContainerID("a1b2c3d4e5f6") == "a1b2c3d4e5f6")
        #expect(try ContainerCommandBuilder.validateContainerID("nginx_proxy-1.prod") == "nginx_proxy-1.prod")

        // Injection payloads must be rejected
        for malicious in ["", "-rf", "abc; rm -rf /", "abc$(whoami)", "abc`id`", "abc | cat", "abc def", "../etc/passwd"] {
            #expect(throws: ContainerControlError.self) {
                _ = try ContainerCommandBuilder.validateContainerID(malicious)
            }
        }

        let cmd = try ContainerCommandBuilder.makeActionAndRefreshCommand(
            runtime: .docker,
            action: .restart,
            containerId: "a1b2c3d4e5f6"
        )
        #expect(cmd.contains("\"$RT\" restart 'a1b2c3d4e5f6'"))
        #expect(cmd.contains("ps -a --filter \"id=a1b2c3d4e5f6\""))

        let logCmd = try ContainerCommandBuilder.makeLogsCommand(
            runtime: .podman,
            containerId: "a1b2c3d4e5f6",
            tailLines: 200,
            timestamps: true
        )
        #expect(logCmd.hasPrefix("sh -c '"))
        #expect(logCmd.hasSuffix("'"))
        let innerLogCmd = String(logCmd.dropFirst("sh -c '".count).dropLast())
        #expect(!innerLogCmd.contains("'"))
        #expect(innerLogCmd.contains("exec 3<&0"))
        #expect(innerLogCmd.contains("\"$RT\" logs --follow --tail 200 --timestamps a1b2c3d4e5f6 </dev/null 3<&- 2>&1"))
        #expect(innerLogCmd.contains("IFS= read -r _ <&3"))
        #expect(innerLogCmd.contains("kill -TERM"))
        #expect(innerLogCmd.contains("kill -KILL"))

        let psLine = "a1b2c3d4e5f67890\t/api-gateway\tnginx:1.27\trunning\tUp 2 minutes (healthy)\t0.0.0.0:443->443/tcp"
        let parsed = ContainerCommandBuilder.parseSinglePSRow(psLine)
        #expect(parsed?.id == "a1b2c3d4e5f6")
        #expect(parsed?.name == "api-gateway")
        #expect(parsed?.state == .running)
        #expect(parsed?.healthBadge == "healthy")
        #expect(parsed?.compactPorts == "443→443/tcp")

        // Stop & restart require confirmation; start does not
        #expect(ContainerAction.start.requiresConfirmation == false)
        #expect(ContainerAction.stop.requiresConfirmation == true)
        #expect(ContainerAction.restart.requiresConfirmation == true)
    }

    @Test("ContainerInspectInfo parses Docker inspect JSON with ports, mounts, networks, secrets, and health logs")
    func containerInspectJSONContract() throws {
        let json = """
        [
          {
            "Id": "9f8e7d6c5b4a3210fedcba9876543210abcdef1234567890",
            "Created": "2027-01-01T10:00:00.123456Z",
            "Name": "/prod-postgres",
            "RestartCount": 2,
            "Driver": "overlay2",
            "Platform": "linux",
            "State": {
              "Status": "running",
              "Pid": 4219,
              "ExitCode": 0,
              "OOMKilled": false,
              "StartedAt": "2027-01-02T08:00:00Z",
              "FinishedAt": "0001-01-01T00:00:00Z",
              "Health": {
                "Status": "healthy",
                "FailingStreak": 0,
                "Log": [
                  {
                    "Start": "2027-01-02T12:00:00Z",
                    "End": "2027-01-02T12:00:01Z",
                    "ExitCode": 0,
                    "Output": "accepting connections"
                  }
                ]
              }
            },
            "HostConfig": {
              "NetworkMode": "backend_net",
              "RestartPolicy": { "Name": "unless-stopped", "MaximumRetryCount": 0 }
            },
            "Config": {
              "Image": "postgres:16-alpine",
              "WorkingDir": "/var/lib/postgresql",
              "Entrypoint": ["docker-entrypoint.sh"],
              "Cmd": ["postgres"],
              "Env": ["POSTGRES_USER=app", "POSTGRES_PASSWORD=topsecret", "TZ=UTC"],
              "Labels": {
                "com.docker.compose.project": "core-db",
                "com.docker.compose.service": "postgres"
              }
            },
            "Mounts": [
              { "Type": "volume", "Source": "/var/lib/docker/volumes/pgdata", "Destination": "/var/lib/postgresql/data", "RW": true }
            ],
            "NetworkSettings": {
              "Ports": {
                "5432/tcp": [{ "HostIp": "127.0.0.1", "HostPort": "5432" }]
              },
              "Networks": {
                "backend_net": { "IPAddress": "172.18.0.5", "Gateway": "172.18.0.1", "MacAddress": "02:42:ac:12:00:05" }
              }
            }
          }
        ]
        """
        let info = try ContainerInspectInfo.parseInspectJSON(Data(json.utf8), runtime: .docker)
        #expect(info.shortId == "9f8e7d6c5b4a")
        #expect(info.name == "prod-postgres")
        #expect(info.image == "postgres:16-alpine")
        #expect(info.pid == 4219)
        #expect(info.restartCount == 2)
        #expect(info.restartPolicy == "unless-stopped")
        #expect(info.finishedAt.isEmpty)
        #expect(info.composeProject == "core-db")
        #expect(info.composeService == "postgres")
        #expect(info.ports.first?.displayString == "127.0.0.1:5432 → 5432/tcp")
        #expect(info.networks.first?.ipAddress == "172.18.0.5")
        #expect(info.mounts.first?.readOnly == false)
        #expect(info.healthStatus == "healthy")
        #expect(info.healthLogs.count == 1)

        let passEnv = info.environment.first(where: { $0.key == "POSTGRES_PASSWORD" })
        let tzEnv = info.environment.first(where: { $0.key == "TZ" })
        #expect(passEnv?.isSensitive == true)
        #expect(tzEnv?.isSensitive == false)
    }

    @Test("ContainerLogFramer & ContainerLogStreamCoordinator strip ANSI, parse timestamps, coalesce bursts, and bound memory")
    func containerLogEnginePerformanceContract() async {
        var framer = ContainerLogFramer()
        let raw = "2027-01-02T12:34:56.789123Z \u{1B}[31mERROR\u{1B}[0m db connection lost\r\n2027-01-02T12:34:57.100Z WARN slow query\n"
        // Feed split across arbitrary 5-byte chunks
        let bytes = Array(raw.utf8)
        var parsed: [ContainerLogLine] = []
        for idx in stride(from: 0, to: bytes.count, by: 5) {
            let chunk = Data(bytes[idx..<min(bytes.count, idx + 5)])
            parsed.append(contentsOf: framer.append(chunk))
        }
        #expect(parsed.count == 2)
        #expect(parsed[0].shortTimestamp == "12:34:56.789")
        #expect(parsed[0].message == "ERROR db connection lost")
        #expect(parsed[0].level == .error)
        #expect(parsed[1].level == .warning)

        // Bounded ring-buffer & coalescing stress test (5,000 lines into 200-line ring buffer)
        let coordinator = ContainerLogStreamCoordinator(capacity: 200, coalesceMilliseconds: 50)
        var flood = ""
        flood.reserveCapacity(180_000)
        for i in 0..<5_000 {
            flood += "2027-01-02T12:00:00.000Z INFO burst log line #\(i)\n"
        }
        let batch = await coordinator.ingest(Data(flood.utf8), forceEmit: true)
        #expect(batch?.lines.count == 200)
        #expect(batch?.totalReceivedCount == 5_000)
        #expect(batch?.droppedCount == 4_800)
        #expect(batch?.lines.last?.message.contains("#4999") == true)

        let matched = await coordinator.filteredLines(matching: "#499")
        #expect(matched.count == 10) // #4990..#4999
    }

    @Test("ServerRuntimeState containersRevision isolates Containers tab from 1s CPU/network ticks")
    @MainActor
    func containersRevisionIsolationContract() async throws {
        let defaults = UserDefaults(suiteName: "core.container.revision.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults, launchArguments: ["--demo"])
        let store = MonitorStore(services: .stub, settings: settings)
        store.bootstrap()

        guard let server = store.servers.first(where: { $0.latestSnapshot?.containers.containers.isEmpty == false }),
              let firstSnap = server.latestSnapshot,
              let firstContainer = firstSnap.containers.containers.first else {
            Issue.record("Demo server with containers should exist")
            return
        }

        let revBefore = server.containersRevision
        // Applying a new metric tick with identical containers must NOT bump containersRevision
        var sameContainersSnap = firstSnap
        sameContainersSnap.timestamp = Date().addingTimeInterval(1)
        sameContainersSnap.cpu.totalPercent += 5.0
        server.applySnapshot(sameContainersSnap)
        #expect(server.containersRevision == revBefore)

        // Performing a demo container action MUST bump containersRevision immediately
        let action: ContainerAction = firstContainer.state.isRunning ? .stop : .start
        let result = await store.performContainerAction(action, containerId: firstContainer.id, on: server.id)
        if case .failure(let err) = result {
            Issue.record("Demo container action failed: \(err)")
        }
        #expect(server.containersRevision == revBefore + 1)

        // Demo inspect & log stream
        let inspect = try await store.inspectContainer(containerId: firstContainer.id, on: server.id)
        #expect(inspect.name == firstContainer.name)

        let logStream = try await store.streamContainerLogs(containerId: firstContainer.id, on: server.id, tailLines: 20, timestamps: true)
        var gotBytes = 0
        for try await chunk in logStream {
            gotBytes += chunk.count
            break
        }
        #expect(gotBytes > 0)
    }
}

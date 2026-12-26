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
    }

    @Test("LocalMacMonitorSession in ServerMonitorCore collects static info and live telemetry")
    func localMacMonitorSessionContract() async throws {
        let info = LocalMacMonitorSession.collectStaticInfo()
        #expect(info.osName == "macOS")
        #expect(info.logicalCores >= 1)

        let session = LocalMacMonitorSession(initialInterval: .oneSecond, includeProcesses: false)
        await session.start()
        defer { session.terminateImmediately() }

        var gotFrame = false
        for await event in session.events {
            if case .metricFrame(let frame) = event {
                #expect(frame.snapshot.memory.totalBytes > 0)
                gotFrame = true
                break
            }
        }
        await session.stop()
        #expect(gotFrame)
    }
    #endif
}

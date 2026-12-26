import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import ServerMonitor
@testable import ServerMonitorCore

// MARK: - 1. AppSettings & ServerConfig Tests

@Suite("AppSettings & ServerConfig Tests")
struct AppSettingsAndConfigTests {
    @MainActor
    @Test("AppSettings defaults, full round-trip persistence, --demo override, and reload suppression")
    func settingsDefaultsPersistenceAndReload() {
        let suiteName = "test.servermonitor.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        #expect(s1.refreshInterval == .twoSeconds)
        #expect(s1.speedUnit == .bytesPerSec)
        #expect(s1.chartTimeRange == .fiveMinutes)
        #expect(s1.showMenuBarIcon == true)
        #expect(s1.pinnedMenuBarServerID == nil)
        #expect(s1.pinnedMenuBarMetric == .iconOnly)
        #expect(s1.keepRunningOnWindowClose == true)
        #expect(s1.showVirtualNetworkInterfaces == false)
        #expect(s1.showAllDiskMounts == false)
        #expect(s1.monitorLocalHost == false)
        #expect(s1.demoModeEnabled == false)

        var changeCallbacks = 0
        s1.onSettingsDidChange = { changeCallbacks += 1 }

        let pinnedID = UUID()
        s1.refreshInterval = .fiveSeconds
        s1.speedUnit = .bitsPerSec
        s1.chartTimeRange = .fifteenMinutes
        s1.showMenuBarIcon = false
        s1.pinnedMenuBarServerID = pinnedID
        s1.pinnedMenuBarMetric = .network
        s1.keepRunningOnWindowClose = false
        s1.showVirtualNetworkInterfaces = true
        s1.showAllDiskMounts = true
        s1.monitorLocalHost = true
        s1.demoModeEnabled = true
        #expect(changeCallbacks == 11)

        // Second instance sharing the same UserDefaults suite restores all 11 properties
        let s2 = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        #expect(s2.refreshInterval == .fiveSeconds)
        #expect(s2.speedUnit == .bitsPerSec)
        #expect(s2.chartTimeRange == .fifteenMinutes)
        #expect(s2.showMenuBarIcon == false)
        #expect(s2.pinnedMenuBarServerID == pinnedID)
        #expect(s2.pinnedMenuBarMetric == .network)
        #expect(s2.keepRunningOnWindowClose == false)
        #expect(s2.showVirtualNetworkInterfaces == true)
        #expect(s2.showAllDiskMounts == true)
        #expect(s2.monitorLocalHost == true)
        #expect(s2.demoModeEnabled == true)

        // reloadFromDefaults must NOT fire onSettingsDidChange
        var s2Callbacks = 0
        s2.onSettingsDidChange = { s2Callbacks += 1 }
        s1.refreshInterval = .oneSecond
        s2.reloadFromDefaults()
        #expect(s2.refreshInterval == .oneSecond)
        #expect(s2Callbacks == 0)

        // CLI --demo overrides persisted false without mutating defaults
        s1.demoModeEnabled = false
        let sDemo = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor", "--demo"])
        #expect(sDemo.demoModeEnabled == true)

        // sidebarWidth persists cleanly, clamps to [min, max], and does NOT fire IPC onSettingsDidChange
        var sidebarCallbacks = 0
        s1.onSettingsDidChange = { sidebarCallbacks += 1 }
        #expect(s1.sidebarWidth == AppSettings.defaultSidebarWidth)
        s1.sidebarWidth = 318.4
        #expect(s1.sidebarWidth == 318)
        #expect(sidebarCallbacks == 0)
        s1.sidebarWidth = 999
        #expect(s1.sidebarWidth == AppSettings.maxSidebarWidth)
        s1.sidebarWidth = 50
        #expect(s1.sidebarWidth == AppSettings.minSidebarWidth)
        s1.sidebarWidth = 340
        let s3 = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        #expect(s3.sidebarWidth == 340)
    }

    @Test("ServerConfig computed properties and SSHConfigHostEntry conversion")
    func serverConfigComputedHelpers() {
        let blankGroup = ServerConfig(name: "Box", group: "   ", host: "10.0.0.5", port: 22, username: "ops")
        #expect(blankGroup.displayGroup == "默认分组")
        #expect(blankGroup.effectiveSSHTarget == "10.0.0.5")
        #expect(blankGroup.displayAddress == "ops@10.0.0.5")

        let customPort = ServerConfig(
            name: "AliasBox",
            group: "Edge",
            host: "10.0.0.6",
            port: 2222,
            username: "",
            authMethod: .sshConfig,
            sshConfigAlias: "edge-tokyo"
        )
        #expect(customPort.displayGroup == "Edge")
        #expect(customPort.effectiveSSHTarget == "edge-tokyo")
        #expect(customPort.displayAddress == "10.0.0.6:2222")

        let entry = SSHConfigHostEntry(
            alias: "pve-home",
            hostName: "192.168.31.210",
            user: "root",
            port: 22,
            identityFile: "~/.ssh/id_ed25519",
            proxyJump: nil
        )
        let cfg = entry.toServerConfig(group: "Homelab", sortOrder: 3)
        #expect(cfg.name == "pve-home")
        #expect(cfg.group == "Homelab")
        #expect(cfg.host == "192.168.31.210")
        #expect(cfg.username == "root")
        #expect(cfg.authMethod == .keyFile(path: "~/.ssh/id_ed25519"))
        #expect(cfg.sshConfigAlias == "pve-home")
        #expect(cfg.sortOrder == 3)
    }
}

// MARK: - 2. MonitorStore CRUD, Reorder Regression & Lossless IPC Tests

@Suite("MonitorStore Extended Tests")
struct MonitorStoreExtendedTests {
    @MainActor
    @Test("Cross-group downward drag reorder preserves group of target without off-by-one shift")
    func crossGroupDownwardReorderRegression() throws {
        let suiteName = "test.servermonitor.crossgroup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let a = ServerConfig(name: "A", group: "G1", host: "10.0.0.1", sortOrder: 0)
        let b = ServerConfig(name: "B", group: "G1", host: "10.0.0.2", sortOrder: 1)
        let c = ServerConfig(name: "C", group: "G2", host: "10.0.0.3", sortOrder: 2)
        let stubStore = StubServerConfigStore(initialServers: [a, b, c])
        let services = MonitorServices(
            configStore: stubStore,
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let store = MonitorStore(services: services, settings: AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"]))
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        // Drag A downward onto B (same group G1, right before C in G2): A MUST remain in G1!
        store.reorderServer(draggedID: a.id, toPositionOf: b.id)
        let persisted = try stubStore.loadServers()
        #expect(persisted.map(\.name) == ["B", "A", "C"])
        #expect(persisted.first(where: { $0.id == a.id })?.group == "G1")
        #expect(persisted.first(where: { $0.id == b.id })?.group == "G1")
        #expect(persisted.first(where: { $0.id == c.id })?.group == "G2")

        // Now explicitly drag B onto C (different group G2): B adopts G2!
        store.reorderServer(draggedID: b.id, toPositionOf: c.id)
        let persisted2 = try stubStore.loadServers()
        #expect(persisted2.first(where: { $0.id == b.id })?.group == "G2")
    }

    @MainActor
    @Test("MonitorStore CRUD, Keychain cleanup, SSH import dedup, and menuBarStatusText")
    func storeCrudImportAndStatusText() throws {
        let suiteName = "test.servermonitor.crud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configStore = StubServerConfigStore()
        let keychain = StubKeychainStore()
        let services = MonitorServices(
            configStore: configStore,
            keychainStore: keychain,
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        // Add server with password
        var s1 = ServerConfig(name: "DB-1", group: "Prod", host: "10.0.1.1", username: "admin", authMethod: .password)
        store.addServer(s1, password: "secret-password")
        #expect(store.servers.count == 1)
        #expect(try keychain.loadPassword(for: s1.id) == "secret-password")

        // Switch authMethod from password -> keyFile clears Keychain entry
        s1.authMethod = .keyFile(path: "~/.ssh/id_ed25519")
        store.updateServer(s1, password: nil)
        #expect(try keychain.loadPassword(for: s1.id) == nil)

        // Import SSH hosts deduplicates existing effectiveSSHTarget:port and intra-batch duplicates
        let dupEntry = SSHConfigHostEntry(alias: "10.0.1.1", hostName: "10.0.1.1", user: "admin", port: 22, identityFile: nil, proxyJump: nil)
        let newEntry = SSHConfigHostEntry(alias: "app-2", hostName: "10.0.1.2", user: "ops", port: 22, identityFile: nil, proxyJump: nil)
        let newEntryDup = SSHConfigHostEntry(alias: "app-2", hostName: "10.0.1.2", user: "ops", port: 22, identityFile: nil, proxyJump: nil)
        store.importSSHHosts([dupEntry, newEntry, newEntryDup], group: "Imported")
        #expect(store.servers.count == 2)
        #expect(store.servers.map(\.config.host) == ["10.0.1.1", "10.0.1.2"])

        // Menu bar status text modes (.iconOnly, .cpu, .network)
        let s1Runtime = store.servers[0]
        s1Runtime.connectionState = .connected
        s1Runtime.latestSnapshot = PreviewFixtures.makeDebianSnapshot(at: Date(), tick: 10)
        store.togglePinServer(id: s1.id)

        settings.pinnedMenuBarMetric = .iconOnly
        #expect(store.menuBarStatusText.isEmpty)

        settings.pinnedMenuBarMetric = .cpu
        #expect(store.menuBarStatusText.hasSuffix("%"))

        settings.pinnedMenuBarMetric = .network
        #expect(store.menuBarStatusText.contains("↓"))
        #expect(store.menuBarStatusText.contains("↑"))

        // Delete currently selected server resets selection back to .overview and unpins
        store.selectSidebarItem(.server(s1.id))
        store.deleteServer(id: s1.id)
        #expect(store.selectedSidebarItem == .overview)
        #expect(store.settings.pinnedMenuBarServerID == nil)
        #expect(store.servers.count == 1)
    }

    @MainActor
    @Test("DualProcessIPC preserves GPUs, containers, reconnecting attempt/countdown, and awaitingHostKey")
    func dualProcessIPCLosslessRoundTrip() throws {
        let suiteName = "test.servermonitor.ipcext.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = ServerConfig(name: "PVE", group: "Home", host: "192.168.31.210")
        let s2 = ServerConfig(name: "Edge", group: "Home", host: "192.168.31.220")
        let s3 = ServerConfig(name: "NewBox", group: "Home", host: "192.168.31.230")

        func makeStore() -> MonitorStore {
            let services = MonitorServices(
                configStore: StubServerConfigStore(initialServers: [s1, s2, s3]),
                keychainStore: StubKeychainStore(),
                sshConfigImporter: StubSSHConfigImporter(),
                hostKeyVerifier: StubHostKeyVerifier(),
                sessionFactory: StubSSHSessionFactory()
            )
            let store = MonitorStore(services: services, settings: AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"]))
            store.bootstrap(startsHidden: true)
            return store
        }

        let uiStore = makeStore()
        let agentStore = makeStore()
        defer {
            uiStore.terminateAllSessionsImmediately()
            agentStore.terminateAllSessionsImmediately()
        }

        let ubuntuSnap = PreviewFixtures.makeUbuntuSnapshot(at: Date(), tick: 8)
        uiStore.servers[0].connectionState = .connected
        uiStore.servers[0].latestSnapshot = ubuntuSnap
        uiStore.servers[1].connectionState = .reconnecting(attempt: 4, nextRetrySeconds: 16, lastError: "Connection reset")
        let challenge = HostKeyChallenge(
            serverId: s3.id,
            host: "192.168.31.230",
            port: 22,
            keyType: "ssh-ed25519",
            fingerprintSHA256: "SHA256:abc123",
            publicKeyLine: "192.168.31.230 ssh-ed25519 AAAAC3"
        )
        uiStore.servers[2].connectionState = .awaitingHostKey(challenge)

        let exported = uiStore.exportLiveSnapshot()
        // Verify slim IPC strips heavy per-core & topProcesses arrays while keeping GPUs & containers
        #expect(exported.servers[0].latestSnapshot?.cpu.perCoreUsage.isEmpty == true)
        #expect(exported.servers[0].latestSnapshot?.topProcesses.isEmpty == true)
        #expect(exported.servers[0].latestSnapshot?.gpus.hasGPU == true)

        let encoded = try JSONEncoder().encode(exported)
        let jsonString = String(decoding: encoded, as: UTF8.self)
        let notif = Notification(
            name: DualProcessIPC.liveSnapshotNotification,
            object: nil,
            userInfo: [DualProcessIPC.payloadKey: jsonString, DualProcessIPC.senderPIDKey: Int32(-999)]
        )
        #expect(DualProcessIPC.isFromSelf(notif) == false)

        let selfNotif = Notification(
            name: DualProcessIPC.liveSnapshotNotification,
            object: nil,
            userInfo: [DualProcessIPC.senderPIDKey: NSNumber(value: DualProcessIPC.currentPID)]
        )
        #expect(DualProcessIPC.isFromSelf(selfNotif) == true)

        let badNotif = Notification(
            name: DualProcessIPC.liveSnapshotNotification,
            object: nil,
            userInfo: [DualProcessIPC.payloadKey: "{not-json"]
        )
        #expect(DualProcessIPC.decodeLiveSnapshot(from: badNotif) == nil)

        let decoded = try #require(DualProcessIPC.decodeLiveSnapshot(from: notif))
        agentStore.applyExternalLiveSnapshot(decoded)

        #expect(agentStore.servers[0].connectionState == .connected)
        #expect(agentStore.servers[0].latestSnapshot?.gpus.devices.first?.name == "Intel UHD Graphics 730")
        #expect(agentStore.servers[1].connectionState == .reconnecting(attempt: 4, nextRetrySeconds: 16, lastError: "Connection reset"))
        #expect(agentStore.servers[2].connectionState == .awaitingHostKey(challenge))
    }

    @MainActor
    @Test("Local host monitoring is pinned first, isolated from remote groups, immutable, and never persisted to servers.json")
    func localHostFixedPositionImmutabilityAndIsolation() throws {
        let suiteName = "test.servermonitor.localhost.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let r1 = ServerConfig(name: "Remote-1", group: "Prod", host: "10.0.0.1", sortOrder: 0)
        let r2 = ServerConfig(name: "Remote-2", group: "Prod", host: "10.0.0.2", sortOrder: 1)
        let stubStore = StubServerConfigStore(initialServers: [r1, r2])
        let services = MonitorServices(
            configStore: stubStore,
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        #expect(store.localHostServer == nil)
        #expect(store.servers.count == 2)

        // Enable local host monitoring -> pinned at index 0, isolated from groupedServers, NOT written to servers.json
        store.setMonitorLocalHost(true)
        #expect(store.localHostServer?.id == ServerConfig.localHostID)
        #expect(store.servers.first?.id == ServerConfig.localHostID)
        #expect(store.groupedServers.flatMap(\.servers).map(\.id) == [r1.id, r2.id])
        #expect(try stubStore.loadServers().contains(where: { $0.isLocalHost }) == false)

        // Immutability: cannot update, delete, or reorder local host
        var hackedLocal = try #require(store.localHostServer?.config)
        hackedLocal.name = "Hacked"
        store.updateServer(hackedLocal)
        #expect(store.localHostServer?.config.name != "Hacked")

        store.deleteServer(id: ServerConfig.localHostID)
        #expect(store.localHostServer != nil)

        store.reorderServer(draggedID: ServerConfig.localHostID, toPositionOf: r2.id)
        store.reorderServer(draggedID: r2.id, toPositionOf: ServerConfig.localHostID)
        #expect(store.servers.first?.id == ServerConfig.localHostID)

        // Reordering remote servers keeps local host strictly at index 0 and never persists local host
        store.reorderServer(draggedID: r2.id, toPositionOf: r1.id)
        #expect(store.servers.map(\.id) == [ServerConfig.localHostID, r2.id, r1.id])
        #expect(try stubStore.loadServers().map(\.id) == [r2.id, r1.id])

        // Select & pin local host, then disable monitorLocalHost -> cleans selection & pin
        store.selectSidebarItem(.server(ServerConfig.localHostID))
        store.togglePinServer(id: ServerConfig.localHostID)
        #expect(store.selectedSidebarItem == .server(ServerConfig.localHostID))
        #expect(store.settings.pinnedMenuBarServerID == ServerConfig.localHostID)

        store.setMonitorLocalHost(false)
        #expect(store.localHostServer == nil)
        #expect(store.selectedSidebarItem == .overview)
        #expect(store.settings.pinnedMenuBarServerID == nil)
    }

    @Test("LocalMacMonitorSession collects native macOS static info and live telemetry without SSH")
    func localMacNativeCollectorProducesValidTelemetry() async throws {
        let info = LocalMacMonitorSession.collectStaticInfo()
        #expect(info.osName == "macOS")
        #expect(info.physicalCores >= 1)
        #expect(info.logicalCores >= info.physicalCores)
        #expect(!info.hostname.isEmpty)
        #expect(!info.architecture.isEmpty)

        #expect(LocalMacMonitorSession.isVirtualMacInterface("lo0") == true)
        #expect(LocalMacMonitorSession.isVirtualMacInterface("utun3") == true)
        #expect(LocalMacMonitorSession.isVirtualMacInterface("awdl0") == true)
        #expect(LocalMacMonitorSession.isVirtualMacInterface("en0") == false)

        let session = LocalMacMonitorSession(initialInterval: .oneSecond, includeProcesses: false)
        await session.start()

        var gotConnected = false
        var gotStatic = false
        var gotFrame: ParsedMetricFrame?

        for await event in session.events {
            switch event {
            case .stateChanged(let state):
                if state == .connected { gotConnected = true }
            case .staticInfo:
                gotStatic = true
            case .metricFrame(let frame):
                gotFrame = frame
                await session.stop()
            default:
                break
            }
            if gotFrame != nil { break }
        }

        #expect(gotConnected)
        #expect(gotStatic)
        let frame = try #require(gotFrame)
        #expect(frame.snapshot.latencyMs == nil)
        #expect(frame.snapshot.uptimeSeconds > 0)
        #expect(frame.snapshot.memory.totalBytes > 0)
        #expect(!frame.snapshot.cpu.perCoreUsage.isEmpty)
        #expect(!frame.snapshot.diskMounts.isEmpty)
    }
}

// MARK: - 3. Formatters & RingBuffer Edge Cases

@Suite("Formatters & RingBuffer Boundary Tests")
struct FormattersAndRingBufferBoundaryTests {
    @Test("MetricFormatters handles NaN, Infinity, -0.0, negatives, and extreme bounds safely")
    func formattersBoundarySafety() {
        #expect(MetricFormatters.formatFixed(.nan, decimals: 1) == "0.0")
        #expect(MetricFormatters.formatFixed(.infinity, decimals: 2) == "0.00")
        #expect(MetricFormatters.formatFixed(-0.0, decimals: 1) == "0.0")
        #expect(MetricFormatters.formatFixed(-12.345, decimals: 2) == "-12.35")

        #expect(formatBytes(Double.nan) == "0 B")
        #expect(formatBytes(-500.0) == "0 B")
        #expect(formatBytes(UInt64(1023)) == "1023 B")
        #expect(formatBytes(UInt64(1024)) == "1.00 KB")

        #expect(formatSpeed(-10, unit: .bytesPerSec) == "0 B/s")
        #expect(formatSpeed(.nan, unit: .bitsPerSec) == "0 bps")
        #expect(formatSpeed(125_000_000, unit: .bitsPerSec) == "1.0 Gbps")

        #expect(MetricFormatters.formatPercent(-5, clampTo100: true) == "0.0%")
        #expect(MetricFormatters.formatPercent(185.4, clampTo100: true) == "100.0%")
        #expect(MetricFormatters.formatPercent(185.4, clampTo100: false) == "185.4%")
        #expect(MetricFormatters.formatPercent(.nan) == "0.0%")

        #expect(formatUptime(-5) == "--")
        #expect(formatUptime(59) == "< 1 分钟")
        #expect(formatUptime(60) == "1 分钟")
        #expect(formatUptime(3660) == "1 小时 1 分")
        #expect(formatUptime(90060) == "1 天 1 小时 1 分")

        #expect(MetricFormatters.formatLatency(-1) == "--")
        #expect(MetricFormatters.formatLatency(.nan) == "--")
        #expect(MetricFormatters.formatLatency(9.94) == "9.9 ms")
        #expect(MetricFormatters.formatLatency(10.0) == "10 ms")

        #expect(MetricFormatters.formatCount(0) == "0")
        #expect(MetricFormatters.formatCount(999) == "999")
        #expect(MetricFormatters.formatCount(1_234_567) == "1,234,567")
        #expect(MetricFormatters.formatCount(-1234) == "-1,234")
        #expect(MetricFormatters.formatLoadAverage(0.42, 0.38, 0.31) == "0.42 / 0.38 / 0.31")
    }

    @Test("RingBuffer handles capacity <= 0, wrapped equality, slice, and wrapped time-window binary search")
    func ringBufferWrappedEdgeCases() {
        var tiny = RingBuffer<Int>(capacity: 0)
        #expect(tiny.capacity == 1)
        tiny.append(10)
        tiny.append(20)
        #expect(tiny.elements == [20])

        var wrapped = RingBuffer<Int>(capacity: 4)
        for v in 1...6 { wrapped.append(v) } // logical [3, 4, 5, 6]
        var fresh = RingBuffer<Int>(capacity: 4)
        for v in 3...6 { fresh.append(v) }
        #expect(wrapped == fresh)
        #expect(wrapped.slice(fromLogicalIndex: 2) == [5, 6])
        #expect(wrapped.suffix(2) == [5, 6])

        // Wrapped TimeSeriesPoint binary search via suffix(within:relativeTo:)
        var tsBuf = RingBuffer<TimeSeriesPoint>(capacity: 5)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<8 {
            tsBuf.append(TimeSeriesPoint(
                timestamp: base.addingTimeInterval(Double(i) * 10),
                cpuTotal: Double(i), cpuUser: 0, cpuSystem: 0, cpuIowait: 0, load1: 0,
                memUsedPercent: 0, memCachedPercent: 0, swapUsedPercent: 0,
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0
            ))
        }
        // Buffer holds t=30, 40, 50, 60, 70
        let last20 = tsBuf.suffix(within: 20, relativeTo: base.addingTimeInterval(70))
        #expect(last20.map(\.cpuTotal) == [5, 6, 7])
        let futureWindow = tsBuf.suffix(within: 5, relativeTo: base.addingTimeInterval(200))
        #expect(futureWindow.isEmpty)
    }
}

// MARK: - 4. Extended GPU, Container, and /proc Parser Edge Cases

@Suite("LinuxMetricsParser Extended Edge Cases")
struct LinuxMetricsParserExtendedTests {
    @Test("Parses Intel rcs/0 % header, Intel Arc dGPU, AMD dGPU, APU GTT fallback, and fdinfo client churn")
    func extendedGpuEdgeCases() async throws {
        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_100_000)
        let t2 = t1.addingTimeInterval(1.0)

        let frame1 = """
        ---UPTIME---
        1000.0 2000.0
        ---GPU---
        TIME_MS=1000000
        DEV\t0000:00:02.0\tcard0\t0x8086\t0x56a0\txe\t0\tIntel Corporation DG2 [Arc A770] (rev 08)
        IGT_HDR\t0000:00:02.0\tFreq MHz act,Power W gpu,RCS/0 %,VCS/0 %,VECS/0 %,BCS/0 %,CCS/0 %
        IGT_ROW\t0000:00:02.0\t2100.0,88.5,42.5,18.0,5.2,1.5,12.4
        DEV\t0000:0a:00.0\tcard1\t0x1002\t0x744c\tamdgpu\t0\tAdvanced Micro Devices, Inc. [AMD/ATI] Navi 31 [Radeon RX 7900 XTX]
        AMD_SYSFS\t0000:0a:00.0\t64\t6442450944\t25769803776\t0\t0\t61000\t210000000\t2450
        DEV\t0000:0b:00.0\tcard2\t0x1002\t0x15bf\tamdgpu\t0\tAdvanced Micro Devices, Inc. [AMD/ATI] Radeon Graphics
        AMD_SYSFS\t0000:0b:00.0\t12\t0\t0\t536870912\t4294967296\t48000\t9000000\t1200
        DEV\t0000:01:00.0\tcard3\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730]
        INTEL_SYSFS\t0000:01:00.0
        FDINFO\t0000:01:00.0\t10\t100000000\t50000000\t0\t0\t0\t104857600
        FDINFO\t0000:01:00.0\t11\t200000000\t0\t0\t0\t0\t52428800
        """

        let first = try await parser.parseMetricFrame(frame1, timestamp: t1, latencyMs: 5, includeVirtualNetwork: false)
        #expect(first.snapshot.gpus.devices.count == 4)

        let arc = first.snapshot.gpus.devices[0]
        #expect(arc.kind == .discrete)
        #expect(arc.engines.count == 5)
        #expect(abs((arc.utilizationPercent ?? 0) - 42.5) < 0.01)

        let amdDgpu = first.snapshot.gpus.devices[1]
        #expect(amdDgpu.kind == .discrete)
        #expect(amdDgpu.memoryIsShared == false)

        let amdApu = first.snapshot.gpus.devices[2]
        #expect(amdApu.kind == .integrated)
        #expect(amdApu.memoryIsShared == true)
        #expect(amdApu.memoryUsedBytes == UInt64(536_870_912))

        // Frame 2: client 11 exits, client 10 advances +300ms render & +200ms video, client 12 spawns fresh
        let frame2 = """
        ---UPTIME---
        1001.0 2002.0
        ---GPU---
        TIME_MS=1001000
        DEV\t0000:01:00.0\tcard3\t0x8086\t0x4692\ti915\t0\tIntel Corporation Alder Lake-S GT1 [UHD Graphics 730]
        INTEL_SYSFS\t0000:01:00.0
        FDINFO\t0000:01:00.0\t10\t400000000\t250000000\t0\t0\t0\t104857600
        FDINFO\t0000:01:00.0\t12\t999000000\t0\t0\t0\t0\t209715200
        """
        let second = try await parser.parseMetricFrame(frame2, timestamp: t2, latencyMs: 5, includeVirtualNetwork: false)
        let igpu = try #require(second.snapshot.gpus.devices.first)
        // New client 12 has no prior baseline -> must NOT spike to 99.9%; only client 10's delta counts (30% render, 20% video)
        #expect(abs((igpu.utilizationPercent ?? 0) - 30.0) < 0.1)
        #expect(igpu.memoryUsedBytes == UInt64(314_572_800))
    }

    @Test("Parses human byte sizes, MemAvailable fallback, dm-only disks, and prunes vanished veth interfaces")
    func parserEdgeCasesAndVethPruning() async throws {
        #expect(LinuxMetricsParser.parseHumanByteSize("512 B") == 512)
        #expect(LinuxMetricsParser.parseHumanByteSize("2 KiB") == 2048)
        #expect(LinuxMetricsParser.parseHumanByteSize("1.5 GiB") == UInt64((1.5 * 1024 * 1024 * 1024).rounded()))
        #expect(LinuxMetricsParser.parseHumanByteSize("10 MB") == 10_000_000)
        #expect(LinuxMetricsParser.parseHumanByteSize("--") == nil)
        #expect(LinuxMetricsParser.parseHumanByteSize("N/A") == nil)

        let parser = LinuxMetricsParser()
        let t1 = Date(timeIntervalSince1970: 1_735_200_000)
        let t2 = t1.addingTimeInterval(2.0)

        // Frame without MemAvailable, dm-0 only diskstats, and a transient veth interface
        let f1 = """
        ---UPTIME---
        500.0 1000.0
        ---MEMINFO---
        MemTotal:       8000000 kB
        MemFree:        1000000 kB
        Buffers:         500000 kB
        Cached:         1500000 kB
        SReclaimable:    500000 kB
        ---NETDEV---
        eth0: 1000 10 0 0 0 0 0 0 2000 10 0 0 0 0 0 0
        veth99a1: 500 5 0 0 0 0 0 0 500 5 0 0 0 0 0 0
        ---DISKSTATS---
        253 0 dm-0 10 0 100 0 20 0 200 0 0 0 0
        """
        let f2 = """
        ---UPTIME---
        502.0 1004.0
        ---MEMINFO---
        MemTotal:       8000000 kB
        MemFree:        1000000 kB
        Buffers:         500000 kB
        Cached:         1500000 kB
        SReclaimable:    500000 kB
        ---NETDEV---
        eth0: 3000 20 0 0 0 0 0 0 6000 20 0 0 0 0 0 0
        ---DISKSTATS---
        253 0 dm-0 20 0 1100 0 40 0 2200 0 0 0 0
        """

        _ = try await parser.parseMetricFrame(f1, timestamp: t1, latencyMs: 5, includeVirtualNetwork: true)
        let res = try await parser.parseMetricFrame(f2, timestamp: t2, latencyMs: 5, includeVirtualNetwork: true)

        // Available = MemFree(1M) + Buffers(0.5M) + Cached(1.5M) + SReclaimable(0.5M) = 3.5M kB
        #expect(res.snapshot.memory.availableBytes == UInt64(3_500_000) * 1024)
        // dm-0 only diskstats must NOT be filtered out: (1000 sectors * 512) / 2s = 256,000 B/s read
        #expect(abs(res.snapshot.diskIO.readBytesPerSec - 256_000) < 1.0)
        #expect(abs(res.snapshot.diskIO.writeBytesPerSec - 512_000) < 1.0)
        // Vanished veth99a1 is gone from current interfaces
        #expect(res.snapshot.network.interfaces.map(\.name) == ["eth0"])
    }
}

// MARK: - 5. Chart Math, Helpers & NonBlockingPipeReader Tests

@Suite("Chart Math, Layout & Pipe Tests")
struct ChartAndTransportHelperTests {
    @MainActor
    @Test("LightweightTimeSeriesChart decimate, niceCeiling, and makeMonotonePath invariants")
    func chartMathInvariants() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let points: [TimeSeriesPoint] = (0..<450).map { i in
            TimeSeriesPoint(
                timestamp: base.addingTimeInterval(Double(i)),
                cpuTotal: Double(i % 100), cpuUser: 0, cpuSystem: 0, cpuIowait: 0, load1: 0,
                memUsedPercent: 0, memCachedPercent: 0, swapUsedPercent: 0,
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0
            )
        }

        let decimated = LightweightTimeSeriesChart<EmptyView>.decimate(points, maxPoints: 120)
        #expect(decimated.count == 120)
        #expect(decimated.first?.timestamp == points.first?.timestamp)
        #expect(decimated.last?.timestamp == points.last?.timestamp)

        // Small input passes through unchanged
        let small = Array(points.prefix(10))
        #expect(LightweightTimeSeriesChart<EmptyView>.decimate(small, maxPoints: 120).count == 10)

        // niceCeiling handles zero, negative, NaN, and normal ranges
        #expect(LightweightTimeSeriesChart<EmptyView>.niceCeiling(for: 0) == 1024)
        #expect(LightweightTimeSeriesChart<EmptyView>.niceCeiling(for: -5) == 1024)
        #expect(LightweightTimeSeriesChart<EmptyView>.niceCeiling(for: .nan) == 1024)
        #expect(LightweightTimeSeriesChart<EmptyView>.niceCeiling(for: 100) == 120)

        // makeMonotonePath handles sharp spikes & duplicate X without exceeding [minY, maxY]
        let sharpPoints = [
            CGPoint(x: 0, y: 100),
            CGPoint(x: 10, y: 0),
            CGPoint(x: 10, y: 0),
            CGPoint(x: 20, y: 100),
            CGPoint(x: 30, y: 50)
        ]
        let path = LightweightTimeSeriesChart<EmptyView>.makeMonotonePath(points: sharpPoints, minY: 0, maxY: 100)
        let bounds = path.boundingRect
        #expect(bounds.minY >= -0.01)
        #expect(bounds.maxY <= 100.01)

        // DetailDashboardHelpers.nearestPoint binary search
        #expect(DetailDashboardHelpers.nearestPoint(in: [], to: base) == nil)
        #expect(DetailDashboardHelpers.nearestPoint(in: small, to: nil) == nil)
        #expect(DetailDashboardHelpers.nearestPoint(in: small, to: base.addingTimeInterval(-50))?.timestamp == base)
        #expect(DetailDashboardHelpers.nearestPoint(in: small, to: base.addingTimeInterval(500))?.timestamp == small.last?.timestamp)
        #expect(DetailDashboardHelpers.nearestPoint(in: small, to: base.addingTimeInterval(4.4))?.timestamp == base.addingTimeInterval(4))
        #expect(DetailDashboardHelpers.nearestPoint(in: small, to: base.addingTimeInterval(4.6))?.timestamp == base.addingTimeInterval(5))
    }

    @Test("NonBlockingPipeReader reads data, returns wouldBlock on empty pipe, and closes cleanly")
    func nonBlockingPipeReaderLifecycle() throws {
        let pipe = Pipe()
        let reader = NonBlockingPipeReader(handle: pipe.fileHandleForReading)

        // Nothing written yet -> must return .wouldBlock (never hang!)
        if case .wouldBlock = reader.readAvailable() {
            // expected
        } else {
            Issue.record("Expected .wouldBlock on empty non-blocking pipe")
        }

        let payload = Data("hello-pipe".utf8)
        try pipe.fileHandleForWriting.write(contentsOf: payload)
        if case .data(let chunk) = reader.readAvailable() {
            #expect(chunk == payload)
        } else {
            Issue.record("Expected .data chunk from pipe")
        }

        try pipe.fileHandleForWriting.close()
        if case .eofOrClosed = reader.readAvailable() {
            // expected
        } else {
            Issue.record("Expected .eofOrClosed after writer closed")
        }

        reader.close()
        // Calling close/readAvailable again after close must remain safe
        reader.close()
        if case .eofOrClosed = reader.readAvailable() {
            // expected
        } else {
            Issue.record("Expected .eofOrClosed after reader.close()")
        }
    }

    @Test("SSHStderrClassifier covers all remaining failure classifications")
    func stderrClassifierAllBranches() {
        #expect(SSHStderrClassifier.classify(stderr: "Host key verification failed.", exitCode: 255) == .fatal("主机密钥验证失败，请确认 ~/.ssh/known_hosts 配置"))
        #expect(SSHStderrClassifier.classify(stderr: "WARNING: UNPROTECTED PRIVATE KEY FILE! bad permissions", exitCode: 255) == .fatal("私钥文件权限过宽，请执行 chmod 600 后重试"))
        #expect(SSHStderrClassifier.classify(stderr: "Could not resolve hostname foo.local", exitCode: 255) == .retryable("无法解析主机名"))
        #expect(SSHStderrClassifier.classify(stderr: "No route to host", exitCode: 255) == .retryable("网络不可达"))
        #expect(SSHStderrClassifier.classify(stderr: "Write failed: Broken pipe", exitCode: 255) == .retryable("SSH 连接已断开"))
        #expect(SSHStderrClassifier.classify(stderr: "", exitCode: 0) == .retryable("SSH 会话已结束，准备重连"))
        #expect(SSHStderrClassifier.classify(stderr: "mystery error", exitCode: 42) == .retryable("SSH 连接异常断开（退出码 42）"))
    }

    @Test("OpenSSHEd25519Encoder generates valid OpenSSH PEM & public key verified by /usr/bin/ssh-keygen")
    func openSSHEd25519EncoderMatchesSystemSSHKeygen() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pubRaw = key.publicKey.rawRepresentation
        let comment = "servermonitor@UnitTest"

        let authorizedLine = OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pubRaw, comment: comment)
        let fingerprint = OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pubRaw)
        let pem = OpenSSHEd25519Encoder.encodeOpenSSHPrivateKeyPEM(
            privateSeed32: key.rawRepresentation,
            publicKeyRaw: pubRaw,
            comment: comment
        )

        #expect(authorizedLine.hasPrefix("ssh-ed25519 "))
        #expect(authorizedLine.hasSuffix(" \(comment)"))
        #expect(fingerprint.hasPrefix("SHA256:"))
        #expect(pem.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
        #expect(pem.hasSuffix("-----END OPENSSH PRIVATE KEY-----\n"))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sm-keygen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let privURL = tempDir.appendingPathComponent("id_ed25519")
        let pubURL = tempDir.appendingPathComponent("id_ed25519.pub")
        try Data(pem.utf8).write(to: privURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privURL.path)
        try Data((authorizedLine + "\n").utf8).write(to: pubURL)

        func runSSHKeygen(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // OpenSSH derives the exact same public key (+ comment) from our pure-Swift CryptoKit PEM!
        let derivedPub = try runSSHKeygen(["-y", "-f", privURL.path])
        let expectedKeyPart = authorizedLine.split(separator: " ").prefix(2).joined(separator: " ")
        #expect(derivedPub == authorizedLine || derivedPub == expectedKeyPart)

        // OpenSSH computes the exact same SHA-256 fingerprint!
        let keygenFPOutput = try runSSHKeygen(["-l", "-E", "sha256", "-f", pubURL.path])
        #expect(keygenFPOutput.contains(fingerprint))
    }

    @MainActor
    @Test("MonitorStore manages device SSH key lifecycle and SSHCommandBuilder builds managedKey args")
    func managedSSHKeyStoreLifecycleAndCommandBuilder() throws {
        let suiteName = "test.servermonitor.managedkey.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keyManager = StubManagedSSHKeyManager(prepopulated: false, materializedPath: "/tmp/device_id_ed25519")
        let keychain = StubKeychainStore()
        let services = MonitorServices(
            configStore: StubServerConfigStore(),
            keychainStore: keychain,
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory(),
            managedSSHKeyManager: keyManager
        )
        let store = MonitorStore(services: services, settings: AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"]))
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        #expect(store.managedSSHKeyInfo == nil)
        let first = try #require(store.ensureManagedSSHKey(comment: "servermonitor@MacTest"))
        #expect(store.managedSSHKeyInfo == first)
        #expect(first.installCommand.contains(first.publicKeyAuthorizedLine))
        #expect(first.installCommand.contains("~/.ssh/authorized_keys"))

        // Calling ensure again returns the exact same key without rotating
        let same = try #require(store.ensureManagedSSHKey())
        #expect(same.fingerprintSHA256 == first.fingerprintSHA256)

        // Regenerate creates a brand-new Ed25519 keypair
        let rotated = try #require(store.regenerateManagedSSHKey())
        #expect(rotated.fingerprintSHA256 != first.fingerprintSHA256)

        // SSHCommandBuilder emits -i <path> -o IdentitiesOnly=yes -o BatchMode=yes for .managedKey
        var cfg = ServerConfig(name: "ManagedBox", host: "10.0.2.5", port: 2222, username: "ops", authMethod: .password)
        store.addServer(cfg, password: "old-password")
        #expect(try keychain.loadPassword(for: cfg.id) == "old-password")

        cfg.authMethod = .managedKey
        store.updateServer(cfg, password: nil)
        #expect(try keychain.loadPassword(for: cfg.id) == nil)

        let args = SSHCommandBuilder.buildArguments(for: cfg, managedKeyPath: "/tmp/device_id_ed25519")
        #expect(args.contains("-i"))
        #expect(args.contains("/tmp/device_id_ed25519"))
        #expect(args.contains("IdentitiesOnly=yes"))
        #expect(args.contains("BatchMode=yes"))
        #expect(args.contains("-p"))
        #expect(args.contains("2222"))
        #expect(args.contains("ops@10.0.2.5"))

        store.deleteManagedSSHKey()
        #expect(store.managedSSHKeyInfo == nil)
    }

    @Test("AppEncryptedVault stores managed SSH keys & passwords encrypted with AES-256-GCM without touching Keychain")
    func appEncryptedVaultEncryptsSecretsOnDisk() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vaultDir = tempDir.appendingPathComponent("vault", isDirectory: true)
        let keysDir = tempDir.appendingPathComponent("keys", isDirectory: true)

        // 1. ManagedSSHKeyService persists Ed25519 key in encrypted vault without Keychain prompts
        let keySvc1 = ManagedSSHKeyService(keyDirectoryURL: keysDir, vaultDirectoryURL: vaultDir)
        #expect(try keySvc1.loadKeyInfo() == nil)
        let created = try keySvc1.ensureKeyExists(comment: "servermonitor@VaultTest")
        let seed = try #require(try keySvc1.loadRawPrivateKeySeed())
        #expect(seed.count == 32)

        // Verify raw encrypted vault file does NOT contain plaintext seed or comment
        let rawEncrypted = try Data(contentsOf: vaultDir.appendingPathComponent("managed_ed25519.enc"))
        #expect(rawEncrypted.range(of: seed) == nil)
        #expect(rawEncrypted.range(of: Data("VaultTest".utf8)) == nil)

        // Second instance pointing at same vault directory reloads the exact same key
        let keySvc2 = ManagedSSHKeyService(keyDirectoryURL: keysDir, vaultDirectoryURL: vaultDir)
        let reloaded = try #require(try keySvc2.loadKeyInfo())
        #expect(reloaded.fingerprintSHA256 == created.fingerprintSHA256)

        // Materialized PEM file has strict 0600 permissions
        let materializedPath = try keySvc2.materializePrivateKeyFile()
        let attrs = try FileManager.default.attributesOfItem(atPath: materializedPath)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        // 2. KeychainService on macOS uses the same encrypted vault cleanly
        let passSvc = KeychainService(vaultDirectoryURL: vaultDir)
        let serverID = UUID()
        try passSvc.savePassword("super-secret-pass-999", for: serverID)
        #expect(try passSvc.loadPassword(for: serverID) == "super-secret-pass-999")
        let rawPassFile = try Data(contentsOf: vaultDir.appendingPathComponent("ssh_passwords.enc"))
        #expect(rawPassFile.range(of: Data("super-secret-pass-999".utf8)) == nil)

        try passSvc.deletePassword(for: serverID)
        #expect(try passSvc.loadPassword(for: serverID) == nil)
    }
}

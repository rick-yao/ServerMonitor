import Foundation
import Testing
@testable import ServerMonitor

@Suite("RingBuffer Tests")
struct RingBufferTests {
    @Test("Appends within capacity preserve insertion order")
    func appendsWithinCapacity() {
        var buffer = RingBuffer<Int>(capacity: 4)
        #expect(buffer.isEmpty)
        #expect(!buffer.isFull)
        #expect(buffer.count == 0)

        buffer.append(10)
        buffer.append(20)
        buffer.append(30)

        #expect(buffer.count == 3)
        #expect(buffer.first == 10)
        #expect(buffer.last == 30)
        #expect(buffer.elements == [10, 20, 30])
        #expect(buffer[0] == 10)
        #expect(buffer[2] == 30)
    }

    @Test("Overwrites oldest items when exceeding fixed capacity")
    func overwritesOldestOnWrapAround() {
        var buffer = RingBuffer<Int>(capacity: 3)
        buffer.append(contentsOf: [1, 2, 3, 4, 5])

        #expect(buffer.isFull)
        #expect(buffer.count == 3)
        #expect(buffer.first == 3)
        #expect(buffer.last == 5)
        #expect(buffer.elements == [3, 4, 5])
        #expect(buffer[0] == 3)
        #expect(buffer[1] == 4)
        #expect(buffer[2] == 5)
    }

    @Test("removeAll resets count and clears storage while preserving capacity")
    func removeAllClearsBuffer() {
        var buffer = RingBuffer<String>(capacity: 5)
        buffer.append(contentsOf: ["a", "b", "c"])
        buffer.removeAll()

        #expect(buffer.isEmpty)
        #expect(buffer.count == 0)
        #expect(buffer.capacity == 5)
        #expect(buffer.elements.isEmpty)
        #expect(buffer.first == nil)
        #expect(buffer.last == nil)
    }

    @Test("TimeSeriesPoint suffix filters accurately by time window")
    func timeWindowSuffix() {
        let now = Date(timeIntervalSince1970: 1_700_000_900)
        let buffer = PreviewFixtures.makeHistory(
            endingAt: now,
            count: 450,
            intervalSeconds: 2,
            builder: PreviewFixtures.makeDebianSnapshot
        )

        #expect(buffer.count == 450)

        let last1m = buffer.suffix(within: 60, relativeTo: now)
        // 0s, 2s, ..., 60s inclusive => 31 samples
        #expect(last1m.count == 31)
        #expect(last1m.first!.timestamp >= now.addingTimeInterval(-60))
        #expect(last1m.last!.timestamp == now)

        let last5m = buffer.suffix(for: .fiveMinutes, relativeTo: now)
        #expect(last5m.count == 151)

        let last15m = buffer.suffix(for: .fifteenMinutes, relativeTo: now)
        #expect(last15m.count == 450)
    }
}

@Suite("Formatters Tests")
struct FormattersTests {
    @Test("Formats byte sizes using base-1024 units")
    func formatsBytes() {
        #expect(formatBytes(UInt64(0)) == "0 B")
        #expect(formatBytes(UInt64(512)) == "512 B")
        #expect(formatBytes(UInt64(1024)) == "1.00 KB")
        #expect(formatBytes(UInt64(15 * 1024 * 1024)) == "15.0 MB")
        #expect(formatBytes(UInt64(16) * 1024 * 1024 * 1024) == "16.0 GB")
    }

    @Test("Formats network speeds in bytes/sec and bits/sec")
    func formatsSpeeds() {
        #expect(formatSpeed(0, unit: .bytesPerSec) == "0 B/s")
        #expect(formatSpeed(0, unit: .bitsPerSec) == "0 bps")
        #expect(formatSpeed(1024 * 1024 * 2.5, unit: .bytesPerSec) == "2.5 MB/s")
        #expect(formatSpeed(125_000, unit: .bitsPerSec) == "1.0 Mbps")
    }

    @Test("Formats percentages, uptime, latency, and counts")
    func formatsOtherMetrics() {
        #expect(formatPercent(42.34) == "42.3%")
        #expect(formatUptime(45) == "< 1 分钟")
        #expect(formatUptime(3600 * 3 + 60 * 12) == "3 小时 12 分")
        #expect(formatUptime(86400 * 14 + 3600 * 6 + 60 * 23) == "14 天 6 小时 23 分")
        #expect(formatLatency(nil) == "--")
        #expect(formatLatency(4.26) == "4.3 ms")
        #expect(formatLatency(28.4) == "28 ms")
        #expect(formatCount(1248) == "1,248")
    }
}

@Suite("MonitorStore Demo & Lifecycle Tests")
struct MonitorStoreTests {
    @Test("Parses --demo-select launch argument")
    @MainActor
    func parsesDemoSelectArg() {
        #expect(MonitorStore.parseDemoSelectIndex(from: ["ServerMonitor", "--demo"]) == nil)
        #expect(MonitorStore.parseDemoSelectIndex(from: ["ServerMonitor", "--demo", "--demo-select=0"]) == 0)
        #expect(MonitorStore.parseDemoSelectIndex(from: ["ServerMonitor", "--demo-select=1"]) == 1)
        #expect(MonitorStore.parseDemoSelectIndex(from: ["ServerMonitor", "--demo-select=-1"]) == nil)
        #expect(MonitorStore.parseDemoSelectIndex(from: ["ServerMonitor", "--demo-select=abc"]) == nil)
    }

    @Test("Demo mode bootstrap populates fixtures, selects target server, and never writes to configStore")
    @MainActor
    func demoBootstrapIsIsolatedFromDiskStore() throws {
        let suiteName = "test.servermonitor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let persistedConfig = ServerConfig(name: "Real Prod", host: "10.0.0.1")
        let configStore = StubServerConfigStore(initialServers: [persistedConfig])
        let services = MonitorServices(
            configStore: configStore,
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor", "--demo", "--demo-select=1"])
        let store = MonitorStore(services: services, settings: settings, initialDemoSelectIndex: 1)

        store.bootstrap()
        defer { store.disconnectAll() }

        #expect(store.servers.count == 3)
        #expect(store.selectedSidebarItem == .server(PreviewFixtures.ubuntuServerID))
        #expect(store.selectedServer?.isVisibleInDetail == true)
        #expect(try configStore.loadServers() == [persistedConfig])
    }

    @Test("terminateAllSessionsImmediately calls terminateImmediately synchronously on active sessions")
    @MainActor
    func terminatesSessionsSynchronously() {
        final class SpySession: SSHMonitoringSession, @unchecked Sendable {
            let serverId: UUID
            let events: AsyncStream<SSHSessionEvent>
            private let continuation: AsyncStream<SSHSessionEvent>.Continuation
            private let lock = NSLock()
            private var terminated = false

            var didTerminateImmediately: Bool {
                lock.withLock { terminated }
            }

            init(serverId: UUID) {
                self.serverId = serverId
                var captured: AsyncStream<SSHSessionEvent>.Continuation!
                self.events = AsyncStream { captured = $0 }
                self.continuation = captured
            }

            func start() async {}
            func stop() async { continuation.finish() }
            func terminateImmediately() {
                lock.withLock { terminated = true }
                continuation.finish()
            }
            func updateInterval(_ interval: RefreshInterval) async {}
            func setProcessCollectionEnabled(_ enabled: Bool) async {}
            func pause() async {}
            func resume() async {}
        }

        final class SpyFactory: SSHSessionFactory, @unchecked Sendable {
            private let lock = NSLock()
            private var created: [SpySession] = []

            var sessions: [SpySession] { lock.withLock { created } }

            func makeSession(
                for config: ServerConfig,
                initialInterval: RefreshInterval,
                includeProcesses: Bool
            ) -> any SSHMonitoringSession {
                let session = SpySession(serverId: config.id)
                lock.withLock { created.append(session) }
                return session
            }
        }

        let suiteName = "test.servermonitor.term.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let factory = SpyFactory()
        let config = ServerConfig(name: "Node 1", host: "10.0.0.2")
        let services = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [config]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: factory
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap()

        #expect(factory.sessions.count == 1)
        #expect(factory.sessions[0].didTerminateImmediately == false)

        store.terminateAllSessionsImmediately()

        // Must already be true synchronously without awaiting any Task.
        #expect(factory.sessions[0].didTerminateImmediately == true)
        #expect(store.servers[0].connectionState == .disconnected)
    }

    @Test("Pinning enforces single-server exclusivity and clears on unpin or delete")
    @MainActor
    func singlePinExclusivity() {
        let suiteName = "test.servermonitor.pin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = ServerConfig(name: "Storage", host: "192.168.1.10")
        let s2 = ServerConfig(name: "Debian", host: "192.168.1.20")
        let services = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [s1, s2]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap()

        #expect(store.explicitlyPinnedServer == nil)

        store.togglePinServer(id: s1.id)
        #expect(store.isServerPinned(s1.id) == true)
        #expect(store.isServerPinned(s2.id) == false)
        #expect(store.explicitlyPinnedServer?.id == s1.id)

        // Pinning a second server must replace the first (only 1 pinned at a time)
        store.togglePinServer(id: s2.id)
        #expect(store.isServerPinned(s1.id) == false)
        #expect(store.isServerPinned(s2.id) == true)
        #expect(store.explicitlyPinnedServer?.id == s2.id)

        // Toggling the pinned server unpins it
        store.togglePinServer(id: s2.id)
        #expect(store.explicitlyPinnedServer == nil)

        // Deleting a pinned server clears the pin
        store.togglePinServer(id: s1.id)
        #expect(store.explicitlyPinnedServer?.id == s1.id)
        store.deleteServer(id: s1.id)
        #expect(store.explicitlyPinnedServer == nil)
    }

    @Test("Switching sidebar selection keeps SSH sessions alive without toggling process collection")
    @MainActor
    func sidebarSwitchDoesNotReloadSessions() async {
        final class SpySession: SSHMonitoringSession, @unchecked Sendable {
            let serverId: UUID
            let initialIncludeProcesses: Bool
            let events: AsyncStream<SSHSessionEvent>
            private let continuation: AsyncStream<SSHSessionEvent>.Continuation
            private let lock = NSLock()
            private var processToggleCount = 0

            var toggledProcessCount: Int {
                lock.withLock { processToggleCount }
            }

            init(serverId: UUID, includeProcesses: Bool) {
                self.serverId = serverId
                self.initialIncludeProcesses = includeProcesses
                var captured: AsyncStream<SSHSessionEvent>.Continuation!
                self.events = AsyncStream { captured = $0 }
                self.continuation = captured
            }

            func start() async {}
            func stop() async { continuation.finish() }
            func terminateImmediately() { continuation.finish() }
            func updateInterval(_ interval: RefreshInterval) async {}
            func setProcessCollectionEnabled(_ enabled: Bool) async {
                lock.withLock { processToggleCount += 1 }
            }
            func pause() async {}
            func resume() async {}
        }

        final class SpyFactory: SSHSessionFactory, @unchecked Sendable {
            private let lock = NSLock()
            private var created: [SpySession] = []

            var sessions: [SpySession] { lock.withLock { created } }

            func makeSession(
                for config: ServerConfig,
                initialInterval: RefreshInterval,
                includeProcesses: Bool
            ) -> any SSHMonitoringSession {
                let session = SpySession(serverId: config.id, includeProcesses: includeProcesses)
                lock.withLock { created.append(session) }
                return session
            }
        }

        let suiteName = "test.servermonitor.sidebar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let factory = SpyFactory()
        let s1 = ServerConfig(name: "Node 1", host: "10.0.0.1")
        let s2 = ServerConfig(name: "Node 2", host: "10.0.0.2")
        let services = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [s1, s2]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: factory
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap()
        defer { store.terminateAllSessionsImmediately() }

        #expect(factory.sessions.count == 2)
        #expect(factory.sessions.allSatisfy { $0.initialIncludeProcesses == true })

        store.selectSidebarItem(.server(s1.id))
        #expect(store.servers[0].isVisibleInDetail == true)
        #expect(store.servers[1].isVisibleInDetail == false)

        store.selectSidebarItem(.server(s2.id))
        #expect(store.servers[0].isVisibleInDetail == false)
        #expect(store.servers[1].isVisibleInDetail == true)

        store.selectSidebarItem(.overview)
        #expect(store.servers[0].isVisibleInDetail == false)
        #expect(store.servers[1].isVisibleInDetail == false)

        await Task.yield()

        // No sessions recreated and no process collection toggles triggered on sidebar navigation
        #expect(factory.sessions.count == 2)
        #expect(factory.sessions.allSatisfy { $0.toggledProcessCount == 0 })
    }

    @Test("Launch at login toggle updates status and preserves real status on error")
    @MainActor
    func launchAtLoginToggleAndErrorHandling() {
        enum FakeError: LocalizedError {
            case denied
            var errorDescription: String? { "权限被拒绝" }
        }

        final class MockLaunchManager: LaunchAtLoginManaging, @unchecked Sendable {
            private let lock = NSLock()
            private var status: LaunchAtLoginStatus = .disabled
            var shouldThrow = false

            func currentStatus() -> LaunchAtLoginStatus {
                lock.withLock { status }
            }

            func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
                if shouldThrow {
                    throw FakeError.denied
                }
                return lock.withLock {
                    status = enabled ? .enabled : .disabled
                    return status
                }
            }

            func openSystemSettingsLoginItems() {}
        }

        let suiteName = "test.servermonitor.login.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = MockLaunchManager()
        let services = MonitorServices(
            configStore: StubServerConfigStore(),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory(),
            launchAtLoginManager: manager
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        let store = MonitorStore(services: services, settings: settings)

        #expect(store.launchAtLoginStatus == .disabled)
        #expect(store.launchAtLoginError == nil)

        store.setLaunchAtLogin(true)
        #expect(store.launchAtLoginStatus == .enabled)
        #expect(store.launchAtLoginError == nil)

        manager.shouldThrow = true
        store.setLaunchAtLogin(false)
        #expect(store.launchAtLoginStatus == .enabled)
        #expect(store.launchAtLoginError?.contains("权限被拒绝") == true)

        manager.shouldThrow = false
        store.setLaunchAtLogin(false)
        #expect(store.launchAtLoginStatus == .disabled)
        #expect(store.launchAtLoginError == nil)
    }

    @Test("Silent login bootstrap loads servers, connects only pinned server, and connects rest on first window open")
    @MainActor
    func silentLoginBootstrapBehavior() {
        final class SpyFactory: SSHSessionFactory, @unchecked Sendable {
            private let lock = NSLock()
            private var ids: [UUID] = []

            var connectedServerIDs: [UUID] { lock.withLock { ids } }

            func makeSession(
                for config: ServerConfig,
                initialInterval: RefreshInterval,
                includeProcesses: Bool
            ) -> any SSHMonitoringSession {
                lock.withLock { ids.append(config.id) }
                return StubSSHMonitoringSession(serverId: config.id)
            }
        }

        let suiteName = "test.servermonitor.silent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = ServerConfig(name: "Pinned", host: "10.0.0.1")
        let s2 = ServerConfig(name: "Secondary", host: "10.0.0.2")
        let factory = SpyFactory()
        let services = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [s1, s2]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: factory
        )
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"])
        settings.pinnedMenuBarServerID = s1.id

        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap(startsHidden: true)
        defer { store.terminateAllSessionsImmediately() }

        #expect(store.servers.count == 2)
        #expect(factory.connectedServerIDs == [s1.id])

        // Opening the main window connects the remaining enabled server
        store.handleMainWindowDidShow()
        #expect(Set(factory.connectedServerIDs) == Set([s1.id, s2.id]))
    }

    @Test("Dual-process live snapshot round-trip mirrors status and metrics into resident store")
    @MainActor
    func dualProcessLiveSnapshotSync() throws {
        let suiteName = "test.servermonitor.ipc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = ServerConfig(name: "Prod", host: "10.0.0.10")
        let uiServices = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [s1]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let agentServices = MonitorServices(
            configStore: StubServerConfigStore(initialServers: [s1]),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )

        let uiStore = MonitorStore(services: uiServices, settings: AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"]))
        let agentStore = MonitorStore(services: agentServices, settings: AppSettings(defaults: defaults, launchArguments: ["ServerMonitor"]))
        uiStore.bootstrap(startsHidden: false)
        agentStore.bootstrap(startsHidden: true)
        defer {
            uiStore.terminateAllSessionsImmediately()
            agentStore.terminateAllSessionsImmediately()
        }

        let sample = PreviewFixtures.makeDebianSnapshot(at: Date(), tick: 5)
        uiStore.servers[0].connectionState = .connected
        uiStore.servers[0].latestSnapshot = sample

        let exported = uiStore.exportLiveSnapshot()
        let data = try JSONEncoder().encode(exported)
        let decoded = try JSONDecoder().decode(IPCProcessLiveSnapshot.self, from: data)

        agentStore.applyExternalLiveSnapshot(decoded)
        #expect(agentStore.servers[0].connectionState == .connected)
        #expect(agentStore.servers[0].latestSnapshot?.containers.totalCount == sample.containers.totalCount)
        #expect(agentStore.servers[0].latestSnapshot?.cpu.totalPercent == sample.cpu.totalPercent)
    }

    @Test("AppVersion formats shortTag and detailedString cleanly")
    func appVersionFormatting() {
        let v = AppVersion(shortVersion: "1.0", buildNumber: "1")
        #expect(v.shortTag == "v1.0")
        #expect(v.detailedString == "1.0 (Build 1)")
    }

    @MainActor
    @Test("reorderServer updates sortOrder, preserves persistence, and syncs grouped order")
    func reorderServerUpdatesSortOrderAndPersists() throws {
        let suiteName = "test.servermonitor.reorder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let a = ServerConfig(name: "A", group: "Prod", host: "10.0.0.1", sortOrder: 0)
        let b = ServerConfig(name: "B", group: "Prod", host: "10.0.0.2", sortOrder: 1)
        let c = ServerConfig(name: "C", group: "Prod", host: "10.0.0.3", sortOrder: 2)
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

        // Move C to position of A -> order becomes [C, A, B]
        store.reorderServer(draggedID: c.id, toPositionOf: a.id)
        let names = store.groupedServers.flatMap(\.servers).map(\.config.name)
        let persisted = try stubStore.loadServers()
        #expect(names == ["C", "A", "B"])
        #expect(persisted.map(\.name) == ["C", "A", "B"])
        #expect(persisted.map(\.sortOrder) == [0, 1, 2])
    }
}

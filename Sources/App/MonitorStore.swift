import Foundation
import Observation

/// Sidebar navigation selection in the main `NavigationSplitView`.
enum SidebarSelection: Hashable, Sendable {
    case overview
    case server(UUID)
}

extension MonitorServices {
    /// Production service graph wired with real SSH transport, Keychain, `~/.ssh/config` parser,
    /// host-key verifier, remote Debian/Ubuntu collector script, and stateful metrics parser.
    static func live(
        includeVirtualNetwork: @escaping @Sendable () -> Bool = {
            UserDefaults.standard.bool(forKey: "sm.showVirtualNetworkInterfaces")
        }
    ) -> MonitorServices {
        let keychainService = KeychainService()
        let hostKeyVerifier = HostKeyVerifier()
        let scriptProvider = RemoteCollectorScriptProvider()
        let sessionFactory = SSHMonitorSessionFactory(
            scriptProvider: scriptProvider,
            parserFactory: { LinuxMetricsParser() },
            keychainStore: keychainService,
            hostKeyVerifier: hostKeyVerifier,
            includeVirtualNetwork: includeVirtualNetwork
        )
        return MonitorServices(
            configStore: ServerConfigStore(),
            keychainStore: keychainService,
            sshConfigImporter: SSHConfigParser(),
            hostKeyVerifier: hostKeyVerifier,
            sessionFactory: sessionFactory,
            launchAtLoginManager: LaunchAtLoginService()
        )
    }
}

/// Central `@MainActor` observable application store coordinating server state,
/// SSH monitoring sessions, persistence, host-key approval, and demo mode.
@Observable
@MainActor
final class MonitorStore {
    // MARK: - Observable State

    var servers: [ServerRuntimeState] = []
    var selectedSidebarItem: SidebarSelection = .overview
    var settings: AppSettings
    var pendingHostKeyChallenge: HostKeyChallenge?
    var isShowingAddServer: Bool = false
    var editingServer: ServerConfig?
    var isShowingSSHImport: Bool = false
    var discoveredSSHHosts: [SSHConfigHostEntry] = []
    var lastErrorMessage: String?
    var launchAtLoginStatus: LaunchAtLoginStatus = .disabled
    var launchAtLoginError: String?

    // MARK: - Private Runtime State

    @ObservationIgnored private var services: MonitorServices
    @ObservationIgnored private var serverByID: [UUID: ServerRuntimeState] = [:]
    @ObservationIgnored private var activeSessions: [UUID: any SSHMonitoringSession] = [:]
    @ObservationIgnored private var sessionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var demoTickTask: Task<Void, Never>?
    @ObservationIgnored private var demoTickCount: Int = 450
    @ObservationIgnored private var hasBootstrapped: Bool = false
    @ObservationIgnored private var hasConnectedInitialEnabledServers: Bool = false
    @ObservationIgnored private let initialDemoSelectIndex: Int?
    @ObservationIgnored private var isMainWindowVisible: Bool = true
    @ObservationIgnored private var isSystemSleeping: Bool = false
    @ObservationIgnored var onPersistedServersDidChange: (() -> Void)?

    init(
        services: MonitorServices = .stub,
        settings: AppSettings = AppSettings(),
        initialDemoSelectIndex: Int? = nil
    ) {
        self.services = services
        self.settings = settings
        self.initialDemoSelectIndex = initialDemoSelectIndex
        self.launchAtLoginStatus = services.launchAtLoginManager.currentStatus()
    }

    /// Extracts an optional `--demo-select=<index>` integer from process launch arguments.
    static func parseDemoSelectIndex(from arguments: [String]) -> Int? {
        for arg in arguments {
            if arg.hasPrefix("--demo-select=") {
                let value = String(arg.dropFirst("--demo-select=".count))
                if let index = Int(value), index >= 0 {
                    return index
                }
            }
        }
        return nil
    }

    // MARK: - Derived Properties

    var selectedServer: ServerRuntimeState? {
        guard case .server(let id) = selectedSidebarItem else { return nil }
        return serverByID[id] ?? servers.first(where: { $0.id == id })
    }

    /// Built-in local Mac entry when `settings.monitorLocalHost` is enabled (always pinned at index 0, immutable).
    var localHostServer: ServerRuntimeState? {
        serverByID[ServerConfig.localHostID]
    }

    /// Remote SSH servers only (excluding the built-in local host).
    var remoteServers: [ServerRuntimeState] {
        servers.filter { !$0.config.isLocalHost }
    }

    /// Remote servers partitioned by `displayGroup` preserving sort order (local host is isolated separately).
    var groupedServers: [(group: String, servers: [ServerRuntimeState])] {
        let sorted = remoteServers.sorted { lhs, rhs in
            if lhs.config.sortOrder != rhs.config.sortOrder {
                return lhs.config.sortOrder < rhs.config.sortOrder
            }
            return lhs.config.name.localizedStandardCompare(rhs.config.name) == .orderedAscending
        }
        var order: [String] = []
        var map: [String: [ServerRuntimeState]] = [:]
        for server in sorted {
            let key = server.config.displayGroup
            if map[key] == nil {
                order.append(key)
                map[key] = []
            }
            map[key, default: []].append(server)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var onlineCount: Int {
        servers.filter { $0.connectionState.isConnected }.count
    }

    var reconnectingCount: Int {
        servers.filter { $0.connectionState.isConnectingOrReconnecting }.count
    }

    var offlineCount: Int {
        servers.count - onlineCount - reconnectingCount
    }

    /// Explicitly pinned server (strictly at most one).
    var explicitlyPinnedServer: ServerRuntimeState? {
        guard let pinnedID = settings.pinnedMenuBarServerID else { return nil }
        return serverByID[pinnedID] ?? servers.first(where: { $0.id == pinnedID })
    }

    func isServerPinned(_ id: UUID) -> Bool {
        settings.pinnedMenuBarServerID == id
    }

    /// Reorders `draggedID` to the visual position of `targetID`, synchronizing `sortOrder`
    /// (and adopting `target`'s group if moved across group boundaries) and persisting to disk.
    /// Built-in local host is permanently fixed at position 0 and cannot be moved or displaced.
    func reorderServer(draggedID: UUID, toPositionOf targetID: UUID) {
        guard draggedID != targetID,
              draggedID != ServerConfig.localHostID,
              targetID != ServerConfig.localHostID else {
            return
        }
        var ordered = groupedServers.flatMap(\.servers)
        guard let fromIndex = ordered.firstIndex(where: { $0.id == draggedID }),
              let toIndex = ordered.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        // Capture target group metadata BEFORE removing `fromIndex` so downward drags don't shift indices.
        let targetConfig = ordered[toIndex].config
        let moved = ordered.remove(at: fromIndex)
        if moved.config.displayGroup != targetConfig.displayGroup {
            moved.config.group = targetConfig.group
        }
        ordered.insert(moved, at: toIndex)

        for (index, runtime) in ordered.enumerated() {
            runtime.config.sortOrder = index
        }
        let localPrefix = localHostServer.map { [$0] } ?? []
        servers = localPrefix + ordered
        rebuildServerIndex()
        persistServersIfNeeded()
    }

    /// Reconnects all enabled servers (or disconnected demo servers when in demo mode).
    func reconnectAllServers() {
        if settings.demoModeEnabled {
            for server in servers where !server.connectionState.isConnected {
                connectServer(id: server.id)
            }
        } else {
            connectAllEnabled()
        }
    }

    /// Enforces single-pin semantics: pins `id` (replacing any previously pinned server), or unpins if already pinned.
    func togglePinServer(id: UUID) {
        if settings.pinnedMenuBarServerID == id {
            settings.pinnedMenuBarServerID = nil
        } else {
            settings.pinnedMenuBarServerID = id
            // If main window is hidden, ensure the newly pinned server stays connected.
            if !isMainWindowVisible && !isSystemSleeping && !settings.demoModeEnabled {
                if let session = activeSessions[id] {
                    Task {
                        await session.resume()
                    }
                } else if let server = serverByID[id] ?? servers.first(where: { $0.id == id }), server.config.isEnabled {
                    connectServer(id: id)
                }
            }
        }
    }

    var pinnedMenuBarServer: ServerRuntimeState? {
        if let explicit = explicitlyPinnedServer {
            return explicit
        }
        return servers.first(where: { $0.connectionState.isConnected }) ?? servers.first
    }

    /// Compact string displayed next to the macOS menu bar icon when pinned metric is enabled.
    var menuBarStatusText: String {
        guard settings.pinnedMenuBarMetric != .iconOnly,
              let server = pinnedMenuBarServer,
              let snapshot = server.latestSnapshot else {
            return ""
        }
        switch settings.pinnedMenuBarMetric {
        case .iconOnly:
            return ""
        case .cpu:
            return MetricFormatters.formatPercent(snapshot.cpu.totalPercent, decimals: 0)
        case .network:
            let rx = snapshot.network.totalRxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
            let tx = snapshot.network.totalTxBytesPerSec(includeVirtual: settings.showVirtualNetworkInterfaces)
            let rxText = MetricFormatters.formatSpeed(rx, unit: settings.speedUnit)
            let txText = MetricFormatters.formatSpeed(tx, unit: settings.speedUnit)
            return "↓\(rxText) ↑\(txText)"
        }
    }

    // MARK: - Lifecycle & Service Injection

    /// Allows replacing backend services before bootstrap.
    func configureServices(_ services: MonitorServices) {
        self.services = services
        self.launchAtLoginStatus = services.launchAtLoginManager.currentStatus()
    }

    // MARK: - Launch at Login

    func refreshLaunchAtLoginStatus() {
        launchAtLoginStatus = services.launchAtLoginManager.currentStatus()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            launchAtLoginStatus = try services.launchAtLoginManager.setEnabled(enabled)
        } catch {
            launchAtLoginStatus = services.launchAtLoginManager.currentStatus()
            launchAtLoginError = (enabled ? "开启开机自启失败：" : "关闭开机自启失败：") + error.localizedDescription
        }
    }

    func openSystemLoginItemsSettings() {
        services.launchAtLoginManager.openSystemSettingsLoginItems()
    }

    func bootstrap(startsHidden: Bool = false) {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        isMainWindowVisible = !startsHidden

        if settings.demoModeEnabled {
            activateDemoMode(applyInitialSelection: !startsHidden)
            if startsHidden {
                handleMainWindowDidHide()
            }
            return
        }

        loadPersistedServers()
        if startsHidden {
            hasConnectedInitialEnabledServers = false
            let keepPinnedAlive = settings.showMenuBarIcon
                && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil)
            if keepPinnedAlive,
               let pinned = pinnedMenuBarServer,
               pinned.config.isEnabled {
                connectServer(id: pinned.id)
            }
        } else {
            hasConnectedInitialEnabledServers = true
            connectAllEnabled()
        }
    }

    // MARK: - Server CRUD

    func addServer(_ config: ServerConfig, password: String? = nil) {
        guard !config.isLocalHost else { return }
        var newConfig = config
        let remotes = remoteServers
        if newConfig.sortOrder == 0 && !remotes.isEmpty {
            newConfig.sortOrder = (remotes.map(\.config.sortOrder).max() ?? -1) + 1
        }

        if case .password = newConfig.authMethod, let password, !password.isEmpty {
            do {
                try services.keychainStore.savePassword(password, for: newConfig.id)
            } catch {
                lastErrorMessage = "保存密码到钥匙串失败：\(error.localizedDescription)"
            }
        }

        let state = ServerRuntimeState(config: newConfig)
        servers.append(state)
        serverByID[state.id] = state
        persistServersIfNeeded()

        if !settings.demoModeEnabled && newConfig.isEnabled {
            connectServer(id: newConfig.id)
        }
    }

    func updateServer(_ config: ServerConfig, password: String? = nil) {
        guard !config.isLocalHost else { return }
        guard let index = servers.firstIndex(where: { $0.id == config.id }) else { return }
        let oldConfig = servers[index].config
        servers[index].config = config

        switch config.authMethod {
        case .password:
            if let password, !password.isEmpty {
                do {
                    try services.keychainStore.savePassword(password, for: config.id)
                } catch {
                    lastErrorMessage = "更新钥匙串密码失败：\(error.localizedDescription)"
                }
            }
        case .sshConfig, .keyFile:
            if case .password = oldConfig.authMethod {
                try? services.keychainStore.deletePassword(for: config.id)
            }
        }

        persistServersIfNeeded()

        if !settings.demoModeEnabled {
            let connectionChanged =
                oldConfig.host != config.host ||
                oldConfig.port != config.port ||
                oldConfig.username != config.username ||
                oldConfig.authMethod != config.authMethod ||
                oldConfig.proxyJump != config.proxyJump ||
                oldConfig.sshConfigAlias != config.sshConfigAlias ||
                oldConfig.isEnabled != config.isEnabled

            if connectionChanged {
                if config.isEnabled {
                    reconnectServer(id: config.id)
                } else {
                    disconnectServer(id: config.id)
                }
            }
        }
    }

    func deleteServer(id: UUID) {
        guard id != ServerConfig.localHostID else { return }
        disconnectServer(id: id)
        servers.removeAll { $0.id == id }
        serverByID.removeValue(forKey: id)
        try? services.keychainStore.deletePassword(for: id)

        if case .server(let selectedID) = selectedSidebarItem, selectedID == id {
            selectedSidebarItem = .overview
        }
        if settings.pinnedMenuBarServerID == id {
            settings.pinnedMenuBarServerID = nil
        }
        if pendingHostKeyChallenge?.serverId == id {
            pendingHostKeyChallenge = nil
        }

        persistServersIfNeeded()
    }

    func loadPassword(for serverId: UUID) -> String? {
        try? services.keychainStore.loadPassword(for: serverId)
    }

    // MARK: - SSH Config Import

    func discoverSSHConfigHosts() {
        if settings.demoModeEnabled {
            discoveredSSHHosts = PreviewFixtures.sampleSSHConfigEntries
            return
        }
        do {
            discoveredSSHHosts = try services.sshConfigImporter.discoverHosts()
        } catch {
            lastErrorMessage = "读取 ~/.ssh/config 失败：\(error.localizedDescription)"
            discoveredSSHHosts = []
        }
    }

    func importSSHHosts(_ entries: [SSHConfigHostEntry], group: String = "SSH 导入") {
        var nextSortOrder = (servers.map(\.config.sortOrder).max() ?? -1) + 1
        var existingTargets = Set(servers.map { "\($0.config.effectiveSSHTarget):\($0.config.port)" })

        for entry in entries {
            let candidate = entry.toServerConfig(group: group, sortOrder: nextSortOrder)
            let key = "\(candidate.effectiveSSHTarget):\(candidate.port)"
            guard existingTargets.insert(key).inserted else { continue }
            addServer(candidate)
            nextSortOrder += 1
        }
    }

    // MARK: - Selection & Detail Visibility

    func selectSidebarItem(_ selection: SidebarSelection) {
        selectedSidebarItem = selection
        syncDetailVisibility()
    }

    func syncDetailVisibility() {
        let activeDetailID: UUID? = if isMainWindowVisible, case .server(let id) = selectedSidebarItem {
            id
        } else {
            nil
        }
        for server in servers {
            let visible = (server.id == activeDetailID)
            if server.isVisibleInDetail != visible {
                server.isVisibleInDetail = visible
            }
        }
    }

    // MARK: - Connection Management

    func connectServer(id: UUID) {
        guard !settings.demoModeEnabled else {
            if let server = servers.first(where: { $0.id == id }) {
                server.connectionState = .connected
                if server.latestSnapshot == nil {
                    let now = Date()
                    let snapshot = PreviewFixtures.makeDebianSnapshot(at: now, tick: demoTickCount)
                    server.applySnapshot(
                        snapshot,
                        point: snapshot.toTimeSeriesPoint(includeVirtualNetwork: settings.showVirtualNetworkInterfaces)
                    )
                }
            }
            return
        }
        guard let server = servers.first(where: { $0.id == id }) else { return }

        stopSession(for: id)
        server.connectionState = .connecting

        let session = services.sessionFactory.makeSession(
            for: server.config,
            initialInterval: settings.refreshInterval,
            includeProcesses: true
        )
        activeSessions[id] = session

        let task = Task { [weak self] in
            let eventTask = Task {
                for await event in session.events {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        self?.handleSessionEvent(event, for: id)
                    }
                }
            }
            await session.start()
            await eventTask.value
        }
        sessionTasks[id] = task
    }

    func disconnectServer(id: UUID) {
        stopSession(for: id)
        if let server = servers.first(where: { $0.id == id }) {
            server.connectionState = .disconnected
        }
    }

    func reconnectServer(id: UUID) {
        disconnectServer(id: id)
        connectServer(id: id)
    }

    func connectAllEnabled() {
        guard !settings.demoModeEnabled else { return }
        hasConnectedInitialEnabledServers = true
        for server in servers where server.config.isEnabled {
            connectServer(id: server.id)
        }
    }

    func disconnectAll() {
        stopDemoTicker()
        for id in Array(activeSessions.keys) {
            stopSession(for: id)
        }
        for server in servers {
            server.connectionState = .disconnected
        }
    }

    /// Synchronously kills all active SSH child processes and releases ephemeral resources
    /// during `NSApplicationDelegate.applicationWillTerminate` without retaining sessions in a `Task`.
    func terminateAllSessionsImmediately() {
        stopDemoTicker()
        for (_, task) in sessionTasks {
            task.cancel()
        }
        sessionTasks.removeAll()
        let sessions = Array(activeSessions.values)
        activeSessions.removeAll()
        if sessions.count > 1 {
            DispatchQueue.concurrentPerform(iterations: sessions.count) { index in
                sessions[index].terminateImmediately()
            }
        } else {
            for session in sessions {
                session.terminateImmediately()
            }
        }
        for server in servers {
            server.connectionState = .disconnected
        }
    }

    // MARK: - Host Key Verification

    func approveHostKey(_ challenge: HostKeyChallenge) {
        pendingHostKeyChallenge = nil
        if settings.demoModeEnabled {
            if let server = servers.first(where: { $0.id == challenge.serverId }) {
                server.connectionState = .connected
            }
            return
        }

        let verifier = services.hostKeyVerifier
        Task { [weak self] in
            do {
                try await verifier.trustHostKey(challenge)
                await MainActor.run {
                    self?.reconnectServer(id: challenge.serverId)
                }
            } catch {
                await MainActor.run {
                    self?.lastErrorMessage = "写入 known_hosts 失败：\(error.localizedDescription)"
                    if let server = self?.servers.first(where: { $0.id == challenge.serverId }) {
                        server.connectionState = .failed("信任主机密钥失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func rejectHostKey(_ challenge: HostKeyChallenge) {
        pendingHostKeyChallenge = nil
        disconnectServer(id: challenge.serverId)
        if let server = servers.first(where: { $0.id == challenge.serverId }) {
            server.connectionState = .failed("已拒绝未知主机密钥（\(challenge.host)）")
        }
    }

    // MARK: - Settings, Window Lifecycle & Sleep / Wake Hooks

    func setRefreshInterval(_ interval: RefreshInterval) {
        settings.refreshInterval = interval
        for session in activeSessions.values {
            Task {
                await session.updateInterval(interval)
            }
        }
        if settings.demoModeEnabled && !isSystemSleeping {
            restartDemoTicker()
        }
    }

    func setMonitorLocalHost(_ enabled: Bool) {
        if settings.monitorLocalHost != enabled {
            settings.monitorLocalHost = enabled
        }
        syncLocalHostPresence(shouldConnect: !isSystemSleeping && (isMainWindowVisible || settings.pinnedMenuBarServerID == ServerConfig.localHostID))
    }

    func setDemoMode(_ enabled: Bool) {
        guard settings.demoModeEnabled != enabled || (enabled && servers.isEmpty) else { return }
        settings.demoModeEnabled = enabled
        if enabled {
            disconnectAll()
            activateDemoMode(applyInitialSelection: false)
        } else {
            stopDemoTicker()
            servers = []
            selectedSidebarItem = .overview
            loadPersistedServers()
            connectAllEnabled()
        }
    }

    func handleSystemWillSleep() {
        isSystemSleeping = true
        stopDemoTicker()
        for session in activeSessions.values {
            Task {
                await session.pause()
            }
        }
    }

    func handleSystemDidWake() {
        isSystemSleeping = false
        if settings.demoModeEnabled {
            if isMainWindowVisible || settings.pinnedMenuBarMetric != .iconOnly {
                restartDemoTicker()
            }
            return
        }

        if isMainWindowVisible {
            for session in activeSessions.values {
                Task {
                    await session.resume()
                }
            }
            syncDetailVisibility()
        } else if settings.showMenuBarIcon && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil),
                  let pinnedID = pinnedMenuBarServer?.id,
                  let pinnedSession = activeSessions[pinnedID] {
            Task {
                await pinnedSession.resume()
            }
        }
    }

    func handleMainWindowDidHide() {
        isMainWindowVisible = false
        syncDetailVisibility()

        let keepPinnedAlive = settings.showMenuBarIcon
            && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil)
        if settings.demoModeEnabled {
            if !keepPinnedAlive {
                stopDemoTicker()
            }
            return
        }

        let pinnedID = keepPinnedAlive ? pinnedMenuBarServer?.id : nil
        for (serverID, session) in activeSessions where serverID != pinnedID {
            Task {
                await session.pause()
            }
        }
    }

    func handleMainWindowDidShow() {
        isMainWindowVisible = true
        guard !isSystemSleeping else { return }

        if settings.demoModeEnabled {
            if demoTickTask == nil {
                restartDemoTicker()
            }
            syncDetailVisibility()
            return
        }

        if !hasConnectedInitialEnabledServers {
            hasConnectedInitialEnabledServers = true
            for server in servers where server.config.isEnabled && activeSessions[server.id] == nil {
                connectServer(id: server.id)
            }
        }

        for session in activeSessions.values {
            Task {
                await session.resume()
            }
        }
        syncDetailVisibility()
    }

    // MARK: - Internal Helpers

    private func loadPersistedServers() {
        do {
            let configs = try services.configStore.loadServers().filter { !$0.isLocalHost }
            var loaded: [ServerRuntimeState] = []
            if settings.monitorLocalHost {
                loaded.append(ServerRuntimeState(config: .makeLocalHostConfig()))
            }
            loaded.append(contentsOf: configs.map { ServerRuntimeState(config: $0) })
            servers = loaded
            rebuildServerIndex()
        } catch {
            lastErrorMessage = "加载服务器列表失败：\(error.localizedDescription)"
            servers = settings.monitorLocalHost ? [ServerRuntimeState(config: .makeLocalHostConfig())] : []
            rebuildServerIndex()
        }
    }

    private func syncLocalHostPresence(shouldConnect: Bool) {
        if settings.monitorLocalHost {
            if serverByID[ServerConfig.localHostID] == nil {
                let state: ServerRuntimeState = settings.demoModeEnabled
                    ? PreviewFixtures.makeLocalMacRuntimeState()
                    : ServerRuntimeState(config: .makeLocalHostConfig())
                servers.insert(state, at: 0)
                rebuildServerIndex()
                if !settings.demoModeEnabled && shouldConnect {
                    connectServer(id: ServerConfig.localHostID)
                }
            }
        } else {
            if serverByID[ServerConfig.localHostID] != nil {
                stopSession(for: ServerConfig.localHostID)
                servers.removeAll { $0.id == ServerConfig.localHostID }
                serverByID.removeValue(forKey: ServerConfig.localHostID)
                if case .server(let selectedID) = selectedSidebarItem, selectedID == ServerConfig.localHostID {
                    selectedSidebarItem = .overview
                }
                if settings.pinnedMenuBarServerID == ServerConfig.localHostID {
                    settings.pinnedMenuBarServerID = nil
                }
            }
        }
    }

    private func rebuildServerIndex() {
        serverByID.removeAll(keepingCapacity: true)
        for server in servers {
            serverByID[server.id] = server
        }
    }

    private func persistServersIfNeeded() {
        guard !settings.demoModeEnabled else { return }
        do {
            // Never persist the virtual built-in local Mac entry into servers.json
            let remoteConfigs = servers.filter { !$0.config.isLocalHost }.map(\.config)
            try services.configStore.saveServers(remoteConfigs)
            onPersistedServersDidChange?()
        } catch {
            lastErrorMessage = "保存服务器列表失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Dual-Process Synchronization

    /// Pauses all local SSH sessions while the dedicated UI process owns live monitoring
    /// so servers never receive duplicate SSH connections.
    func pauseAllSessionsForExternalUI() {
        isMainWindowVisible = false
        stopDemoTicker()
        for session in activeSessions.values {
            Task {
                await session.pause()
            }
        }
    }

    /// Resumes lightweight pinned-server monitoring in the resident agent process after the UI process exits.
    func resumeBackgroundPinnedSessionIfNeeded() {
        isMainWindowVisible = false
        reloadFromExternalChange(isExternalUIActive: false)
        guard !isSystemSleeping else { return }

        let keepPinnedAlive = settings.showMenuBarIcon
            && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil)

        if settings.demoModeEnabled {
            if keepPinnedAlive {
                restartDemoTicker()
            } else {
                stopDemoTicker()
            }
            return
        }

        let pinnedID = keepPinnedAlive ? pinnedMenuBarServer?.id : nil
        for server in servers {
            if server.id == pinnedID, server.config.isEnabled {
                if let session = activeSessions[server.id] {
                    Task { await session.resume() }
                } else {
                    connectServer(id: server.id)
                }
            } else if let session = activeSessions[server.id] {
                Task { await session.pause() }
            }
        }
    }

    /// Reloads persisted settings and server configs modified by the sibling process.
    func reloadFromExternalChange(isExternalUIActive: Bool) {
        let wasDemo = settings.demoModeEnabled
        let oldInterval = settings.refreshInterval
        let oldPinnedID = settings.pinnedMenuBarServerID

        settings.reloadFromDefaults()

        if settings.demoModeEnabled != wasDemo {
            if settings.demoModeEnabled {
                disconnectAll()
                activateDemoMode(applyInitialSelection: false)
                if isExternalUIActive || !isMainWindowVisible {
                    let keepPinnedAlive = settings.showMenuBarIcon
                        && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil)
                    if isExternalUIActive || !keepPinnedAlive {
                        stopDemoTicker()
                    }
                }
            } else {
                stopDemoTicker()
                servers = []
                serverByID.removeAll()
                loadPersistedServers()
                if !isExternalUIActive && isMainWindowVisible {
                    connectAllEnabled()
                }
            }
            return
        }

        if !settings.demoModeEnabled {
            if let rawDiskConfigs = try? services.configStore.loadServers() {
                let diskConfigs = rawDiskConfigs.filter { !$0.isLocalHost }
                let existingMap = serverByID
                var newIDs = Set(diskConfigs.map(\.id))
                if settings.monitorLocalHost {
                    newIDs.insert(ServerConfig.localHostID)
                }

                for oldID in Array(activeSessions.keys) where !newIDs.contains(oldID) {
                    stopSession(for: oldID)
                }

                var updatedServers: [ServerRuntimeState] = []
                updatedServers.reserveCapacity(diskConfigs.count + (settings.monitorLocalHost ? 1 : 0))

                if settings.monitorLocalHost {
                    if let existingLocal = existingMap[ServerConfig.localHostID] {
                        updatedServers.append(existingLocal)
                    } else {
                        let localState = ServerRuntimeState(config: .makeLocalHostConfig())
                        updatedServers.append(localState)
                    }
                }

                for cfg in diskConfigs {
                    if let existing = existingMap[cfg.id] {
                        let oldCfg = existing.config
                        existing.config = cfg
                        updatedServers.append(existing)

                        let connChanged =
                            oldCfg.host != cfg.host ||
                            oldCfg.port != cfg.port ||
                            oldCfg.username != cfg.username ||
                            oldCfg.authMethod != cfg.authMethod ||
                            oldCfg.proxyJump != cfg.proxyJump ||
                            oldCfg.sshConfigAlias != cfg.sshConfigAlias ||
                            oldCfg.isEnabled != cfg.isEnabled

                        if connChanged && !isExternalUIActive {
                            if cfg.isEnabled && (isMainWindowVisible || cfg.id == pinnedMenuBarServer?.id) {
                                reconnectServer(id: cfg.id)
                            } else if !cfg.isEnabled {
                                disconnectServer(id: cfg.id)
                            }
                        }
                    } else {
                        let state = ServerRuntimeState(config: cfg)
                        updatedServers.append(state)
                        if !isExternalUIActive && cfg.isEnabled && isMainWindowVisible {
                            connectServer(id: cfg.id)
                        }
                    }
                }
                servers = updatedServers
                rebuildServerIndex()

                if settings.monitorLocalHost,
                   !isExternalUIActive,
                   activeSessions[ServerConfig.localHostID] == nil,
                   (isMainWindowVisible || settings.pinnedMenuBarServerID == ServerConfig.localHostID) {
                    connectServer(id: ServerConfig.localHostID)
                } else if !settings.monitorLocalHost {
                    if case .server(let selID) = selectedSidebarItem, selID == ServerConfig.localHostID {
                        selectedSidebarItem = .overview
                    }
                }
            }
        } else {
            syncLocalHostPresence(shouldConnect: false)
        }

        if settings.refreshInterval != oldInterval {
            let interval = settings.refreshInterval
            for session in activeSessions.values {
                Task { await session.updateInterval(interval) }
            }
        }

        if !isExternalUIActive && !isMainWindowVisible && !settings.demoModeEnabled && settings.pinnedMenuBarServerID != oldPinnedID {
            let keepPinnedAlive = settings.showMenuBarIcon
                && (settings.pinnedMenuBarMetric != .iconOnly || explicitlyPinnedServer != nil)
            let pinnedID = keepPinnedAlive ? pinnedMenuBarServer?.id : nil
            for server in servers {
                if server.id == pinnedID, server.config.isEnabled {
                    if let session = activeSessions[server.id] {
                        Task { await session.resume() }
                    } else {
                        connectServer(id: server.id)
                    }
                } else if let session = activeSessions[server.id] {
                    Task { await session.pause() }
                }
            }
        }
    }

    func exportLiveSnapshot() -> IPCProcessLiveSnapshot {
        let pinnedID = settings.pinnedMenuBarServerID
        let items = servers.map { server in
            let statusKind: String
            var reconnectAttempt: Int?
            var reconnectNextRetrySeconds: Int?
            var hostKeyChallenge: HostKeyChallenge?

            switch server.connectionState {
            case .connected:
                statusKind = "connected"
            case .connecting:
                statusKind = "connecting"
            case .reconnecting(let attempt, let nextRetry, _):
                statusKind = "reconnecting"
                reconnectAttempt = attempt
                reconnectNextRetrySeconds = nextRetry
            case .awaitingHostKey(let challenge):
                statusKind = "awaitingHostKey"
                hostKeyChallenge = challenge
            case .failed:
                statusKind = "failed"
            case .disconnected:
                statusKind = "disconnected"
            }

            // Strip heavy UI-only arrays (per-core CPU bars & Top 20 process table) from IPC payload;
            // the resident menu bar popover only displays summary metrics, GPUs, and containers.
            let slimSnapshot: MetricSnapshot? = server.latestSnapshot.map { snap in
                var slim = snap
                slim.cpu.perCoreUsage = []
                slim.topProcesses = []
                return slim
            }

            let includeStatic = (pinnedID == nil || server.id == pinnedID)
            return IPCProcessLiveSnapshot.ServerItem(
                id: server.id,
                statusKind: statusKind,
                statusLabel: server.connectionState.statusLabel,
                errorDetail: server.connectionState.errorDetail,
                reconnectAttempt: reconnectAttempt,
                reconnectNextRetrySeconds: reconnectNextRetrySeconds,
                hostKeyChallenge: hostKeyChallenge,
                staticInfo: includeStatic ? server.staticInfo : nil,
                latestSnapshot: slimSnapshot
            )
        }
        return IPCProcessLiveSnapshot(servers: items)
    }

    func applyExternalLiveSnapshot(_ payload: IPCProcessLiveSnapshot) {
        for item in payload.servers {
            guard let server = serverByID[item.id] ?? servers.first(where: { $0.id == item.id }) else {
                continue
            }
            switch item.statusKind {
            case "connected":
                server.connectionState = .connected
            case "connecting":
                server.connectionState = .connecting
            case "reconnecting":
                server.connectionState = .reconnecting(
                    attempt: item.reconnectAttempt ?? 1,
                    nextRetrySeconds: item.reconnectNextRetrySeconds ?? 2,
                    lastError: item.errorDetail ?? ""
                )
            case "awaitingHostKey":
                if let challenge = item.hostKeyChallenge {
                    server.connectionState = .awaitingHostKey(challenge)
                } else {
                    server.connectionState = .disconnected
                }
            case "failed":
                server.connectionState = .failed(item.errorDetail ?? item.statusLabel)
            default:
                server.connectionState = .disconnected
            }
            if let info = item.staticInfo {
                server.staticInfo = info
            }
            if let snap = item.latestSnapshot {
                server.latestSnapshot = snap
                server.lastUpdated = snap.timestamp
            }
        }
    }

    private func stopSession(for serverId: UUID) {
        sessionTasks[serverId]?.cancel()
        sessionTasks.removeValue(forKey: serverId)
        if let session = activeSessions.removeValue(forKey: serverId) {
            Task {
                await session.stop()
            }
        }
    }

    private func handleSessionEvent(_ event: SSHSessionEvent, for serverId: UUID) {
        guard let server = serverByID[serverId] ?? servers.first(where: { $0.id == serverId }) else { return }
        switch event {
        case .stateChanged(let state):
            server.connectionState = state
            if case .awaitingHostKey(let challenge) = state {
                pendingHostKeyChallenge = challenge
            }
        case .staticInfo(let info):
            server.staticInfo = info
        case .metricFrame(let frame):
            let point = frame.snapshot.toTimeSeriesPoint(
                includeVirtualNetwork: settings.showVirtualNetworkInterfaces
            )
            server.applySnapshot(frame.snapshot, point: point)
            if !server.connectionState.isConnected {
                server.connectionState = .connected
            }
        case .latencyMeasured(let latencyMs):
            if var latest = server.latestSnapshot {
                latest.latencyMs = latencyMs
                server.latestSnapshot = latest
            }
        case .diagnostic:
            break
        }
    }

    private func activateDemoMode(applyInitialSelection: Bool) {
        var demoServers = PreviewFixtures.makeDemoRuntimeStates()
        if settings.monitorLocalHost {
            demoServers.insert(PreviewFixtures.makeLocalMacRuntimeState(), at: 0)
        }
        servers = demoServers
        rebuildServerIndex()
        demoTickCount = 450
        if applyInitialSelection,
           let index = initialDemoSelectIndex,
           servers.indices.contains(index) {
            selectedSidebarItem = .server(servers[index].id)
        } else if !applyInitialSelection {
            selectedSidebarItem = .overview
        }
        syncDetailVisibility()
        restartDemoTicker()
    }

    private func restartDemoTicker() {
        stopDemoTicker()
        let interval = settings.refreshInterval.timeInterval
        demoTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    self?.stepDemoTick()
                }
            }
        }
    }

    private func stopDemoTicker() {
        demoTickTask?.cancel()
        demoTickTask = nil
    }

    private func stepDemoTick() {
        guard settings.demoModeEnabled else { return }
        demoTickCount += 1
        let now = Date()
        for server in servers where server.connectionState.isConnected {
            let snapshot: MetricSnapshot
            if server.config.isLocalHost {
                snapshot = PreviewFixtures.makeLocalMacSnapshot(at: now, tick: demoTickCount)
            } else if server.id == PreviewFixtures.ubuntuServerID {
                snapshot = PreviewFixtures.makeUbuntuSnapshot(at: now, tick: demoTickCount)
            } else {
                snapshot = PreviewFixtures.makeDebianSnapshot(at: now, tick: demoTickCount)
            }
            server.applySnapshot(
                snapshot,
                point: snapshot.toTimeSeriesPoint(includeVirtualNetwork: settings.showVirtualNetworkInterfaces)
            )
        }
    }
}

import Foundation

// MARK: - Persistence & Keychain Protocols

/// Stores and loads user-configured servers (excluding passwords, which live in Keychain).
protocol ServerConfigStoring: Sendable {
    func loadServers() throws -> [ServerConfig]
    func saveServers(_ servers: [ServerConfig]) throws
}

/// Securely stores SSH passwords in macOS Keychain keyed by server UUID.
protocol KeychainStoring: Sendable {
    func savePassword(_ password: String, for serverId: UUID) throws
    func loadPassword(for serverId: UUID) throws -> String?
    func deletePassword(for serverId: UUID) throws
}

/// Discovers remote hosts from `~/.ssh/config` (and optional `Include` files).
protocol SSHConfigImporting: Sendable {
    func discoverHosts() throws -> [SSHConfigHostEntry]
}

// MARK: - Host Key Verification

/// Outcome of verifying a remote host's SSH public key against `~/.ssh/known_hosts`.
enum HostKeyVerificationResult: Equatable, Sendable {
    case trusted
    case untrusted(HostKeyChallenge)
    case mismatch(expectedFingerprint: String, actual: HostKeyChallenge)
    case failed(String)
}

/// Verifies SSH host keys via `ssh-keyscan` / `~/.ssh/known_hosts` and appends user-approved keys.
protocol HostKeyVerifying: Sendable {
    func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult
    func trustHostKey(_ challenge: HostKeyChallenge) async throws
}

// MARK: - Remote Metrics Parsing

/// Combined output of parsing one periodic metrics frame from the remote collector script.
struct ParsedMetricFrame: Sendable {
    let snapshot: MetricSnapshot
    let point: TimeSeriesPoint

    init(snapshot: MetricSnapshot, point: TimeSeriesPoint) {
        self.snapshot = snapshot
        self.point = point
    }
}

/// Stateful per-session parser for remote collector output frames.
///
/// Designed for actor conformance under Swift 6 strict concurrency so delta calculations
/// (CPU jiffies, NIC counters, disk sectors) remain race-free without manual locks.
protocol MetricsFrameParsing: Sendable {
    /// Parses the one-time static header frame into `StaticSystemInfo`.
    func parseStaticHeader(_ rawText: String, sshTargetHost: String) throws -> StaticSystemInfo

    /// Parses a periodic telemetry frame, updating internal delta state to compute rates.
    func parseMetricFrame(
        _ rawText: String,
        timestamp: Date,
        latencyMs: Double?,
        includeVirtualNetwork: Bool
    ) async throws -> ParsedMetricFrame

    /// Clears prior delta samples (called when reconnecting an SSH session).
    func resetState() async
}

/// Optional protocol implemented by the remote collector script generator so transport and parser stay decoupled.
protocol RemoteCollectorScriptProviding: Sendable {
    var staticBeginMarker: String { get }
    var staticEndMarker: String { get }
    var frameBeginMarker: String { get }
    var frameEndMarker: String { get }

    func makeCollectorScript(intervalSeconds: Int, includeProcesses: Bool) -> String
}

// MARK: - SSH Monitoring Session

/// Events streamed from a single background SSH monitoring session to `MonitorStore`.
enum SSHSessionEvent: Sendable {
    case stateChanged(ServerConnectionState)
    case staticInfo(StaticSystemInfo)
    case metricFrame(ParsedMetricFrame)
    case latencyMeasured(Double)
    case diagnostic(String)
}

/// Long-lived agentless SSH monitoring session for one remote server.
protocol SSHMonitoringSession: Sendable {
    var serverId: UUID { get }
    var events: AsyncStream<SSHSessionEvent> { get }

    func start() async
    func stop() async
    /// Synchronously terminates any underlying child process and ephemeral resources
    /// during app termination when async tasks cannot finish before `exit(0)`.
    func terminateImmediately()
    func updateInterval(_ interval: RefreshInterval) async
    func setProcessCollectionEnabled(_ enabled: Bool) async
    func pause() async
    func resume() async
}

extension SSHMonitoringSession {
    func terminateImmediately() {}
}

/// Factory that creates configured `SSHMonitoringSession` instances for `MonitorStore`.
protocol SSHSessionFactory: Sendable {
    func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession
}

// MARK: - Launch at Login

/// Normalized state of macOS "Open at Login" registration.
enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable

    var isEnabled: Bool {
        self == .enabled || self == .requiresApproval
    }
}

/// Manages macOS login item registration (`SMAppService.mainApp`).
protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() -> LaunchAtLoginStatus
    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
    func openSystemSettingsLoginItems()
}

// MARK: - Dependency Injection Container

/// Aggregates backend services consumed by `MonitorStore`.
struct MonitorServices: Sendable {
    var configStore: any ServerConfigStoring
    var keychainStore: any KeychainStoring
    var sshConfigImporter: any SSHConfigImporting
    var hostKeyVerifier: any HostKeyVerifying
    var sessionFactory: any SSHSessionFactory
    var launchAtLoginManager: any LaunchAtLoginManaging

    init(
        configStore: any ServerConfigStoring,
        keychainStore: any KeychainStoring,
        sshConfigImporter: any SSHConfigImporting,
        hostKeyVerifier: any HostKeyVerifying,
        sessionFactory: any SSHSessionFactory,
        launchAtLoginManager: any LaunchAtLoginManaging = StubLaunchAtLoginManager()
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.sshConfigImporter = sshConfigImporter
        self.hostKeyVerifier = hostKeyVerifier
        self.sessionFactory = sessionFactory
        self.launchAtLoginManager = launchAtLoginManager
    }

    static let stub = MonitorServices(
        configStore: StubServerConfigStore(),
        keychainStore: StubKeychainStore(),
        sshConfigImporter: StubSSHConfigImporter(),
        hostKeyVerifier: StubHostKeyVerifier(),
        sessionFactory: StubSSHSessionFactory(),
        launchAtLoginManager: StubLaunchAtLoginManager()
    )
}

// MARK: - Default Stubs (Replaced When Backend Services Are Wired)

final class StubServerConfigStore: ServerConfigStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ServerConfig]

    init(initialServers: [ServerConfig] = []) {
        self.storage = initialServers
    }

    func loadServers() throws -> [ServerConfig] {
        lock.withLock { storage }
    }

    func saveServers(_ servers: [ServerConfig]) throws {
        lock.withLock { storage = servers }
    }
}

final class StubKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [UUID: String] = [:]

    func savePassword(_ password: String, for serverId: UUID) throws {
        lock.withLock { passwords[serverId] = password }
    }

    func loadPassword(for serverId: UUID) throws -> String? {
        lock.withLock { passwords[serverId] }
    }

    func deletePassword(for serverId: UUID) throws {
        lock.withLock { _ = passwords.removeValue(forKey: serverId) }
    }
}

struct StubSSHConfigImporter: SSHConfigImporting {
    func discoverHosts() throws -> [SSHConfigHostEntry] {
        []
    }
}

struct StubHostKeyVerifier: HostKeyVerifying {
    func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult {
        .trusted
    }

    func trustHostKey(_ challenge: HostKeyChallenge) async throws {}
}

final class StubSSHMonitoringSession: SSHMonitoringSession, @unchecked Sendable {
    let serverId: UUID
    let events: AsyncStream<SSHSessionEvent>
    private let continuation: AsyncStream<SSHSessionEvent>.Continuation

    init(serverId: UUID) {
        self.serverId = serverId
        var captured: AsyncStream<SSHSessionEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    func start() async {
        continuation.yield(.stateChanged(.failed("SSH 后端服务尚未接入")))
    }

    func stop() async {
        continuation.yield(.stateChanged(.disconnected))
        continuation.finish()
    }

    func terminateImmediately() {
        continuation.finish()
    }

    func updateInterval(_ interval: RefreshInterval) async {}
    func setProcessCollectionEnabled(_ enabled: Bool) async {}
    func pause() async {}
    func resume() async {}
}

struct StubSSHSessionFactory: SSHSessionFactory {
    func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession {
        StubSSHMonitoringSession(serverId: config.id)
    }
}

final class StubLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var status: LaunchAtLoginStatus

    init(initialStatus: LaunchAtLoginStatus = .disabled) {
        self.status = initialStatus
    }

    func currentStatus() -> LaunchAtLoginStatus {
        lock.withLock { status }
    }

    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        lock.withLock {
            status = enabled ? .enabled : .disabled
            return status
        }
    }

    func openSystemSettingsLoginItems() {}
}

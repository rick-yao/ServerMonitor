import Foundation

// MARK: - Persistence & Keychain Protocols

/// Stores and loads user-configured servers (excluding passwords, which live in Keychain).
public protocol ServerConfigStoring: Sendable {
    func loadServers() throws -> [ServerConfig]
    func saveServers(_ servers: [ServerConfig]) throws
}

/// Securely stores SSH passwords in Keychain keyed by server UUID.
public protocol KeychainStoring: Sendable {
    func savePassword(_ password: String, for serverId: UUID) throws
    func loadPassword(for serverId: UUID) throws -> String?
    func deletePassword(for serverId: UUID) throws
}

/// Discovers remote hosts from `~/.ssh/config` (and optional `Include` files).
public protocol SSHConfigImporting: Sendable {
    func discoverHosts() throws -> [SSHConfigHostEntry]
}

// MARK: - Host Key Verification

/// Outcome of verifying a remote host's SSH public key against `known_hosts`.
public enum HostKeyVerificationResult: Equatable, Sendable {
    case trusted
    case untrusted(HostKeyChallenge)
    case mismatch(expectedFingerprint: String, actual: HostKeyChallenge)
    case failed(String)
}

/// Verifies SSH host keys and persists user-approved keys.
public protocol HostKeyVerifying: Sendable {
    func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult
    func trustHostKey(_ challenge: HostKeyChallenge) async throws
}

// MARK: - Remote Metrics Parsing

/// Combined output of parsing one periodic metrics frame from the remote collector script.
public struct ParsedMetricFrame: Sendable {
    public let snapshot: MetricSnapshot
    public let point: TimeSeriesPoint

    public init(snapshot: MetricSnapshot, point: TimeSeriesPoint) {
        self.snapshot = snapshot
        self.point = point
    }
}

/// Stateful per-session parser for remote collector output frames.
public protocol MetricsFrameParsing: Sendable {
    func parseStaticHeader(_ rawText: String, sshTargetHost: String) throws -> StaticSystemInfo
    func parseMetricFrame(
        _ rawText: String,
        timestamp: Date,
        latencyMs: Double?,
        includeVirtualNetwork: Bool
    ) async throws -> ParsedMetricFrame
    func resetState() async
}

/// Optional protocol implemented by the remote collector script generator so transport and parser stay decoupled.
public protocol RemoteCollectorScriptProviding: Sendable {
    var staticBeginMarker: String { get }
    var staticEndMarker: String { get }
    var frameBeginMarker: String { get }
    var frameEndMarker: String { get }

    func makeCollectorScript(intervalSeconds: Int, includeProcesses: Bool) -> String
}

// MARK: - SSH Monitoring Session

/// Events streamed from a single background SSH monitoring session to `MonitorStore`.
public enum SSHSessionEvent: Sendable {
    case stateChanged(ServerConnectionState)
    case staticInfo(StaticSystemInfo)
    case metricFrame(ParsedMetricFrame)
    case latencyMeasured(Double)
    case diagnostic(String)
}

/// Long-lived agentless monitoring session for one server (SSH or local Mac).
public protocol SSHMonitoringSession: Sendable {
    var serverId: UUID { get }
    var events: AsyncStream<SSHSessionEvent> { get }

    func start() async
    func stop() async
    func terminateImmediately()
    func updateInterval(_ interval: RefreshInterval) async
    func setProcessCollectionEnabled(_ enabled: Bool) async
    func pause() async
    func resume() async

    /// Executes a lifecycle action (`start`/`stop`/`restart`) on one container, returning an
    /// immediately refreshed `ContainerEntry` when available.
    func executeContainerAction(
        _ action: ContainerAction,
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerEntry?

    /// Fetches on-demand full container metadata via `docker inspect` / `podman inspect`.
    func inspectContainer(
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerInspectInfo

    /// Streams real-time stdout/stderr UTF-8 chunks from `docker/podman logs --follow`.
    /// Cancelling consumption terminates the underlying SSH subchannel / local subprocess.
    func streamContainerLogs(
        containerId: String,
        runtime: ContainerRuntimeKind?,
        tailLines: Int,
        timestamps: Bool
    ) async throws -> AsyncThrowingStream<Data, Error>
}

public extension SSHMonitoringSession {
    func terminateImmediately() {}

    func executeContainerAction(
        _ action: ContainerAction,
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerEntry? {
        throw ContainerControlError.unsupported
    }

    func inspectContainer(
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerInspectInfo {
        throw ContainerControlError.unsupported
    }

    func streamContainerLogs(
        containerId: String,
        runtime: ContainerRuntimeKind?,
        tailLines: Int,
        timestamps: Bool
    ) async throws -> AsyncThrowingStream<Data, Error> {
        throw ContainerControlError.unsupported
    }
}

/// Factory that creates configured `SSHMonitoringSession` instances for `MonitorStore`.
public protocol SSHSessionFactory: Sendable {
    func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession
}

// MARK: - Launch at Login

/// Normalized state of macOS "Open at Login" registration.
public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable

    public var isEnabled: Bool {
        self == .enabled || self == .requiresApproval
    }
}

/// Manages macOS login item registration (`SMAppService.mainApp`).
public protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() -> LaunchAtLoginStatus
    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
    func openSystemSettingsLoginItems()
}

// MARK: - Dependency Injection Container

/// Aggregates backend services consumed by `MonitorStore`.
public struct MonitorServices: Sendable {
    public var configStore: any ServerConfigStoring
    public var keychainStore: any KeychainStoring
    public var sshConfigImporter: any SSHConfigImporting
    public var hostKeyVerifier: any HostKeyVerifying
    public var sessionFactory: any SSHSessionFactory
    public var launchAtLoginManager: any LaunchAtLoginManaging
    public var managedSSHKeyManager: any ManagedSSHKeyManaging

    public init(
        configStore: any ServerConfigStoring,
        keychainStore: any KeychainStoring,
        sshConfigImporter: any SSHConfigImporting,
        hostKeyVerifier: any HostKeyVerifying,
        sessionFactory: any SSHSessionFactory,
        launchAtLoginManager: any LaunchAtLoginManaging = StubLaunchAtLoginManager(),
        managedSSHKeyManager: any ManagedSSHKeyManaging = StubManagedSSHKeyManager()
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.sshConfigImporter = sshConfigImporter
        self.hostKeyVerifier = hostKeyVerifier
        self.sessionFactory = sessionFactory
        self.launchAtLoginManager = launchAtLoginManager
        self.managedSSHKeyManager = managedSSHKeyManager
    }

    public static let stub = MonitorServices(
        configStore: StubServerConfigStore(),
        keychainStore: StubKeychainStore(),
        sshConfigImporter: StubSSHConfigImporter(),
        hostKeyVerifier: StubHostKeyVerifier(),
        sessionFactory: StubSSHSessionFactory(),
        launchAtLoginManager: StubLaunchAtLoginManager(),
        managedSSHKeyManager: StubManagedSSHKeyManager()
    )
}

// MARK: - Default Stubs (Used by Previews & Unit Tests)

public final class StubServerConfigStore: ServerConfigStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ServerConfig]

    public init(initialServers: [ServerConfig] = []) {
        self.storage = initialServers
    }

    public func loadServers() throws -> [ServerConfig] {
        lock.withLock { storage }
    }

    public func saveServers(_ servers: [ServerConfig]) throws {
        lock.withLock { storage = servers }
    }
}

public final class StubKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [UUID: String] = [:]

    public init() {}

    public func savePassword(_ password: String, for serverId: UUID) throws {
        lock.withLock { passwords[serverId] = password }
    }

    public func loadPassword(for serverId: UUID) throws -> String? {
        lock.withLock { passwords[serverId] }
    }

    public func deletePassword(for serverId: UUID) throws {
        lock.withLock { _ = passwords.removeValue(forKey: serverId) }
    }
}

public struct StubSSHConfigImporter: SSHConfigImporting {
    public init() {}
    public func discoverHosts() throws -> [SSHConfigHostEntry] { [] }
}

public struct StubHostKeyVerifier: HostKeyVerifying {
    public init() {}
    public func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult {
        .trusted
    }
    public func trustHostKey(_ challenge: HostKeyChallenge) async throws {}
}

public final class StubSSHMonitoringSession: SSHMonitoringSession, @unchecked Sendable {
    public let serverId: UUID
    public let events: AsyncStream<SSHSessionEvent>
    private let continuation: AsyncStream<SSHSessionEvent>.Continuation

    public init(serverId: UUID) {
        self.serverId = serverId
        var captured: AsyncStream<SSHSessionEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    public func start() async {
        continuation.yield(.stateChanged(.failed("SSH 后端服务尚未接入")))
    }

    public func stop() async {
        continuation.yield(.stateChanged(.disconnected))
        continuation.finish()
    }

    public func terminateImmediately() {
        continuation.finish()
    }

    public func updateInterval(_ interval: RefreshInterval) async {}
    public func setProcessCollectionEnabled(_ enabled: Bool) async {}
    public func pause() async {}
    public func resume() async {}
}

public struct StubSSHSessionFactory: SSHSessionFactory {
    public init() {}
    public func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession {
        StubSSHMonitoringSession(serverId: config.id)
    }
}

public final class StubLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var status: LaunchAtLoginStatus

    public init(initialStatus: LaunchAtLoginStatus = .disabled) {
        self.status = initialStatus
    }

    public func currentStatus() -> LaunchAtLoginStatus {
        lock.withLock { status }
    }

    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        lock.withLock {
            status = enabled ? .enabled : .disabled
            return status
        }
    }

    public func openSystemSettingsLoginItems() {}
}

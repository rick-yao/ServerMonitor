import Foundation

/// Factory producing configured `SSHStreamSession` instances wired with the remote collector script,
/// per-session stateful metrics parser, Keychain password store, and host key verifier.
struct SSHMonitorSessionFactory: SSHSessionFactory, Sendable {
    private let scriptProvider: any RemoteCollectorScriptProviding
    private let parserFactory: @Sendable () -> any MetricsFrameParsing
    private let keychainStore: any KeychainStoring
    private let hostKeyVerifier: any HostKeyVerifying
    private let managedKeyManager: any ManagedSSHKeyManaging
    private let includeVirtualNetwork: @Sendable () -> Bool

    init(
        scriptProvider: any RemoteCollectorScriptProviding,
        parserFactory: @escaping @Sendable () -> any MetricsFrameParsing,
        keychainStore: any KeychainStoring = KeychainService(),
        hostKeyVerifier: any HostKeyVerifying = HostKeyVerifier(),
        managedKeyManager: any ManagedSSHKeyManaging = ManagedSSHKeyService(),
        includeVirtualNetwork: @escaping @Sendable () -> Bool = { false }
    ) {
        self.scriptProvider = scriptProvider
        self.parserFactory = parserFactory
        self.keychainStore = keychainStore
        self.hostKeyVerifier = hostKeyVerifier
        self.managedKeyManager = managedKeyManager
        self.includeVirtualNetwork = includeVirtualNetwork
    }

    func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession {
        if config.isLocalHost {
            return LocalMacMonitorSession(
                serverId: config.id,
                initialInterval: initialInterval,
                includeProcesses: includeProcesses,
                includeVirtualNetwork: includeVirtualNetwork
            )
        }
        return SSHStreamSession(
            config: config,
            initialInterval: initialInterval,
            includeProcesses: includeProcesses,
            scriptProvider: scriptProvider,
            metricsParser: parserFactory(),
            keychainStore: keychainStore,
            hostKeyVerifier: hostKeyVerifier,
            managedKeyManager: managedKeyManager,
            includeVirtualNetwork: includeVirtualNetwork
        )
    }
}

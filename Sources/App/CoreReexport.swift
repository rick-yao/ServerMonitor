@_exported import ServerMonitorCore
import Foundation

extension MonitorServices {
    /// macOS production service graph wired with `/usr/bin/ssh` transport, local Mac native collector,
    /// Keychain password & managed Ed25519 SSH key storage, `~/.ssh/config` importer, and host-key verifier.
    static func live(
        includeVirtualNetwork: @escaping @Sendable () -> Bool = {
            UserDefaults.standard.bool(forKey: "sm.showVirtualNetworkInterfaces")
        }
    ) -> MonitorServices {
        let keychainService = KeychainService()
        let managedKeyService = ManagedSSHKeyService()
        let hostKeyVerifier = HostKeyVerifier()
        let scriptProvider = RemoteCollectorScriptProvider()
        let sessionFactory = SSHMonitorSessionFactory(
            scriptProvider: scriptProvider,
            parserFactory: { LinuxMetricsParser() },
            keychainStore: keychainService,
            hostKeyVerifier: hostKeyVerifier,
            managedKeyManager: managedKeyService,
            includeVirtualNetwork: includeVirtualNetwork
        )
        return MonitorServices(
            configStore: ServerConfigStore(),
            keychainStore: keychainService,
            sshConfigImporter: SSHConfigParser(),
            hostKeyVerifier: hostKeyVerifier,
            sessionFactory: sessionFactory,
            launchAtLoginManager: LaunchAtLoginService(),
            managedSSHKeyManager: managedKeyService
        )
    }
}

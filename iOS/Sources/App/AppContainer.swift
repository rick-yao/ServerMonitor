import Foundation
import ServerMonitorCore
import UIKit

/// Thread-safe mirror for settings read from background SSH parsing tasks.
final class ThreadSafeBoolFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    init(_ initial: Bool) {
        self.flag = initial
    }

    func get() -> Bool {
        lock.withLock { flag }
    }

    func set(_ newValue: Bool) {
        lock.withLock { flag = newValue }
    }
}

/// Root dependency container assembling `ServerMonitorCore` services and the iOS `swift-nio-ssh` transport.
@MainActor
final class AppContainer {
    private static let keepScreenAwakeKey = "sm.ios.keepScreenAwake"

    let settings: AppSettings
    let hostKeyVerifier: IOSHostKeyVerifier
    let store: MonitorStore
    private let includeVirtualNetworkFlag: ThreadSafeBoolFlag

    var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: Self.keepScreenAwakeKey)
            applyIdleTimerState(isActive: true)
        }
    }

    init() {
        self.keepScreenAwake = UserDefaults.standard.bool(forKey: Self.keepScreenAwakeKey)
        let settings = AppSettings()
        // Built-in local macOS monitoring is not applicable on iOS.
        if settings.monitorLocalHost {
            settings.monitorLocalHost = false
        }

        let virtualFlag = ThreadSafeBoolFlag(settings.showVirtualNetworkInterfaces)
        settings.onSettingsDidChange = { [weak settings] in
            guard let settings else { return }
            virtualFlag.set(settings.showVirtualNetworkInterfaces)
        }

        let configStore = ServerConfigStore()
        let keychainStore = KeychainService()
        let managedKeyService = ManagedSSHKeyService()
        let hostKeyVerifier = IOSHostKeyVerifier()
        let sessionFactory = NIOSSHSessionFactory(
            keychainStore: keychainStore,
            managedSSHKeyManager: managedKeyService,
            hostKeyVerifier: hostKeyVerifier,
            includeVirtualNetworkProvider: { virtualFlag.get() }
        )

        let services = MonitorServices(
            configStore: configStore,
            keychainStore: keychainStore,
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: hostKeyVerifier,
            sessionFactory: sessionFactory,
            launchAtLoginManager: StubLaunchAtLoginManager(),
            managedSSHKeyManager: managedKeyService
        )

        self.settings = settings
        self.hostKeyVerifier = hostKeyVerifier
        self.includeVirtualNetworkFlag = virtualFlag
        self.store = MonitorStore(services: services, settings: settings)
    }

    func bootstrapIfNeeded() {
        store.bootstrap(startsHidden: false)
        applyIdleTimerState(isActive: true)
    }

    func applyIdleTimerState(isActive: Bool) {
        UIApplication.shared.isIdleTimerDisabled = isActive && keepScreenAwake
    }

    /// Suggested default comment for device-dedicated Ed25519 key generation.
    var defaultKeyComment: String {
        "servermonitor@iPhone"
    }
}

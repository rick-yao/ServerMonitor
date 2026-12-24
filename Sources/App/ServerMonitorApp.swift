import AppKit
import SwiftUI

/// Bridges macOS window-close lifecycle, app hide/unhide, termination cleanup,
/// and system sleep/wake notifications into `MonitorStore`.
final class AppDelegate: NSObject, NSApplicationDelegate, @unchecked Sendable {
    @MainActor weak var monitorStore: MonitorStore?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var hideObserver: NSObjectProtocol?
    private var unhideObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default

        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitorStore?.handleSystemWillSleep()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitorStore?.handleSystemDidWake()
            }
        }

        hideObserver = appCenter.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitorStore?.handleMainWindowDidHide()
            }
        }

        unhideObserver = appCenter.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitorStore?.handleMainWindowDidShow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            guard let store = monitorStore else { return false }
            return !store.settings.keepRunningOnWindowClose
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            monitorStore?.terminateAllSessionsImmediately()
        }
    }

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default
        if let sleepObserver {
            workspaceCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            workspaceCenter.removeObserver(wakeObserver)
        }
        if let hideObserver {
            appCenter.removeObserver(hideObserver)
        }
        if let unhideObserver {
            appCenter.removeObserver(unhideObserver)
        }
    }
}

@main
struct ServerMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: MonitorStore

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let demoSelectIndex = MonitorStore.parseDemoSelectIndex(from: arguments)
        let effectiveArguments = demoSelectIndex != nil && !arguments.contains("--demo")
            ? arguments + ["--demo"]
            : arguments
        let settings = AppSettings(launchArguments: effectiveArguments)
        let store = MonitorStore(
            services: .live(),
            settings: settings,
            initialDemoSelectIndex: demoSelectIndex
        )
        _store = State(initialValue: store)
    }

    var body: some Scene {
        WindowGroup("ServerMonitor", id: "main") {
            MainWindowView(store: store) { runtime in
                ServerDetailView(runtime: runtime, store: store)
            }
            .frame(minWidth: 960, minHeight: 620)
            .onAppear {
                appDelegate.monitorStore = store
                store.bootstrap()
                store.handleMainWindowDidShow()
            }
            .onDisappear {
                store.handleMainWindowDidHide()
            }
        }
        .defaultSize(width: 1240, height: 800)

        MenuBarExtra(isInserted: $store.settings.showMenuBarIcon) {
            MenuBarPopoverView(store: store)
        } label: {
            MenuBarLabelView(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}

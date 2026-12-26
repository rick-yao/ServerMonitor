import AppKit
import SwiftUI

/// Bridges macOS window-close lifecycle, Dock visibility, app hide/unhide,
/// termination cleanup, and system sleep/wake notifications into `MonitorStore`.
final class AppDelegate: NSObject, NSApplicationDelegate, @unchecked Sendable {
    @MainActor weak var monitorStore: MonitorStore?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var hideObserver: NSObjectProtocol?
    private var unhideObserver: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.disableSystemAutoFillHeuristics()
    }

    static func disableSystemAutoFillHeuristics() {
        UserDefaults.standard.register(defaults: [
            "NSAutoFillHeuristicControllerEnabled": false
        ])
    }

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

        appCenter.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    @objc
    @MainActor
    private func handleWindowWillClose(_ notification: Notification) {
        let closingWindow = notification.object as? NSWindow
        if let closingWindow, !isRegularAppWindow(closingWindow) {
            return
        }
        let closingWindowNumber = closingWindow?.windowNumber
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.hideDockIconIfNoRegularWindowsOpen(excludingWindowNumber: closingWindowNumber)
        }
    }

    @MainActor
    func ensureRegularActivationPolicyIfNeeded() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    @MainActor
    func hideDockIconIfNoRegularWindowsOpen(excludingWindowNumber: Int? = nil) {
        guard let store = monitorStore else { return }
        guard store.settings.keepRunningOnWindowClose,
              store.settings.showMenuBarIcon else {
            return
        }
        guard !hasOpenRegularWindow(excludingWindowNumber: excludingWindowNumber) else {
            return
        }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @MainActor
    private func hasOpenRegularWindow(excludingWindowNumber: Int? = nil) -> Bool {
        NSApp.windows.contains { window in
            if let excludingWindowNumber, window.windowNumber == excludingWindowNumber {
                return false
            }
            return isRegularAppWindow(window)
                && (window.isVisible || window.isMiniaturized)
        }
    }

    @MainActor
    private func isRegularAppWindow(_ window: NSWindow) -> Bool {
        if let rawID = window.identifier?.rawValue,
           rawID.hasPrefix("main") || rawID.localizedCaseInsensitiveContains("settings") {
            return window.level == .normal && window.sheetParent == nil
        }
        guard !(window is NSPanel) else { return false }
        guard window.level == .normal else { return false }
        guard window.styleMask.contains(.titled) else { return false }
        guard window.sheetParent == nil else { return false }
        return window.canBecomeMain
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            ensureRegularActivationPolicyIfNeeded()
        }
        return true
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
        appCenter.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
    }
}

@main
struct ServerMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: MonitorStore

    init() {
        AppDelegate.disableSystemAutoFillHeuristics()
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
                appDelegate.ensureRegularActivationPolicyIfNeeded()
                store.bootstrap()
                store.handleMainWindowDidShow()
            }
            .onDisappear {
                store.handleMainWindowDidHide()
                appDelegate.hideDockIconIfNoRegularWindowsOpen()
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
                .onAppear {
                    appDelegate.monitorStore = store
                    appDelegate.ensureRegularActivationPolicyIfNeeded()
                }
        }
    }
}

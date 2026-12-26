import AppKit
import CoreServices
import Darwin
import Observation
import QuartzCore
import SwiftUI

/// Entry point using a lightweight AppKit lifecycle so background menu-bar execution
/// never retains hidden SwiftUI `WindowGroup` / `MenuBarExtra` view graphs, Metal layers,
/// or unpurged malloc dirty pages when no window or popover is open.
@main
enum ServerMonitorLauncher {
    @MainActor
    static func main() {
        AppDelegate.disableSystemAutoFillHeuristics()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

/// Manages the macOS menu bar `NSStatusItem`, on-demand `NSPopover`, on-demand Main & Settings
/// `NSWindow` instances, Dock visibility, sleep/wake hooks, and aggressive idle memory reclamation.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private(set) var store: MonitorStore!

    private var statusItem: NSStatusItem?
    private var statusButtonAppearanceObservation: NSKeyValueObservation?
    private var popover: NSPopover?
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    private var launchedAsLoginItem: Bool = false
    private var memoryReclaimTask: Task<Void, Never>?

    private nonisolated(unsafe) var sleepObserver: NSObjectProtocol?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var hideObserver: NSObjectProtocol?
    private nonisolated(unsafe) var unhideObserver: NSObjectProtocol?

    nonisolated static func disableSystemAutoFillHeuristics() {
        UserDefaults.standard.register(defaults: [
            "NSAutoFillHeuristicControllerEnabled": false
        ])
    }

    private static func detectCurrentAppleEventIsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        guard event.eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    private static var hasBackgroundLaunchArgument: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--background") || args.contains("--launch-at-login")
    }

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    // MARK: - NSApplicationDelegate

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.disableSystemAutoFillHeuristics()
        if Self.detectCurrentAppleEventIsLoginItem() {
            launchedAsLoginItem = true
        }
        installMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.detectCurrentAppleEventIsLoginItem() {
            launchedAsLoginItem = true
        }

        let arguments = ProcessInfo.processInfo.arguments
        let demoSelectIndex = MonitorStore.parseDemoSelectIndex(from: arguments)
        let effectiveArguments = demoSelectIndex != nil && !arguments.contains("--demo")
            ? arguments + ["--demo"]
            : arguments
        let settings = AppSettings(launchArguments: effectiveArguments)
        store = MonitorStore(
            services: .live(),
            settings: settings,
            initialDemoSelectIndex: demoSelectIndex
        )

        registerSystemObservers()

        guard !Self.isRunningUnitTests else {
            return
        }

        syncStatusItemPresenceAndAppearance()
        startStatusBarObservationLoop()

        let shouldStartSilentlyInMenuBar =
            (launchedAsLoginItem || Self.hasBackgroundLaunchArgument)
            && store.settings.showMenuBarIcon
            && demoSelectIndex == nil

        if shouldStartSilentlyInMenuBar {
            if NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
            store.bootstrap(startsHidden: true)
            scheduleMemoryReclaim(delaySeconds: 0.4)
        } else {
            store.bootstrap(startsHidden: false)
            openMainWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isRunningUnitTests else { return false }
        if !flag || mainWindow == nil {
            openMainWindow()
        } else {
            ensureRegularActivationPolicyIfNeeded()
            mainWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard let store else { return false }
        return !store.settings.keepRunningOnWindowClose
    }

    func applicationWillTerminate(_ notification: Notification) {
        memoryReclaimTask?.cancel()
        store?.terminateAllSessionsImmediately()
    }

    // MARK: - Status Bar (`NSStatusItem`) & On-Demand `NSPopover`

    private func startStatusBarObservationLoop() {
        withObservationTracking {
            _ = store.settings.showMenuBarIcon
            _ = store.settings.pinnedMenuBarMetric
            _ = store.settings.pinnedMenuBarServerID
            _ = store.menuBarStatusText
            _ = store.explicitlyPinnedServer?.connectionState
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncStatusItemPresenceAndAppearance()
                self.startStatusBarObservationLoop()
            }
        }
    }

    private func syncStatusItemPresenceAndAppearance() {
        guard let store else { return }

        if store.settings.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    button.target = self
                    button.action = #selector(toggleStatusBarPopover(_:))
                    button.imagePosition = .imageLeading
                    statusButtonAppearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                        Task { @MainActor [weak self] in
                            self?.updateStatusItemButtonVisuals()
                        }
                    }
                }
                statusItem = item
            }
            updateStatusItemButtonVisuals()
        } else {
            closePopoverImmediately()
            statusButtonAppearanceObservation?.invalidate()
            statusButtonAppearanceObservation = nil
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
            ensureRegularActivationPolicyIfNeeded()
        }
    }

    private func updateStatusItemButtonVisuals() {
        guard let store, let button = statusItem?.button else { return }

        let isDarkMenuBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let pinned = store.explicitlyPinnedServer {
            button.image = MenuBarIconRenderer.badgedServerIcon(
                isConnected: pinned.connectionState.isConnected,
                isDarkMode: isDarkMenuBar
            )
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            let symbol = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor")?
                .withSymbolConfiguration(config)
            symbol?.isTemplate = true
            button.image = symbol
        }

        let statusText = store.menuBarStatusText
        if statusText.isEmpty {
            button.title = ""
            button.imagePosition = .imageOnly
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
            button.attributedTitle = NSAttributedString(
                string: " " + statusText,
                attributes: [.font: font]
            )
            button.imagePosition = .imageLeading
        }
    }

    @objc
    private func toggleStatusBarPopover(_ sender: Any?) {
        if let existing = popover, existing.isShown {
            existing.performClose(sender)
            return
        }
        showPopover()
    }

    private func showPopover() {
        guard let store, let button = statusItem?.button else { return }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let rootView = MenuBarPopoverView(
            store: store,
            onOpenMainWindow: { [weak self] in
                self?.openMainWindow()
            },
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            },
            onDismiss: { [weak self] in
                self?.closePopoverImmediately()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = [.preferredContentSize]
        pop.contentViewController = hostingController

        popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    private func closePopoverImmediately() {
        guard let pop = popover else { return }
        if pop.isShown {
            pop.performClose(nil)
        } else {
            tearDownPopover()
        }
    }

    private func tearDownPopover() {
        guard let pop = popover else { return }
        pop.delegate = nil
        pop.contentViewController = nil
        popover = nil
        scheduleMemoryReclaim(delaySeconds: 0.25)
    }

    func popoverDidClose(_ notification: Notification) {
        tearDownPopover()
    }

    // MARK: - On-Demand Main Window & Settings Window

    func openMainWindow() {
        guard let store else { return }
        ensureRegularActivationPolicyIfNeeded()

        if let existing = mainWindow {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            store.handleMainWindowDidShow()
            NSApp.activate()
            return
        }

        let rootView = MainWindowView(
            store: store,
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            }
        ) { runtime in
            ServerDetailView(runtime: runtime, store: store)
        }
        .frame(minWidth: 960, minHeight: 620)

        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.title = "ServerMonitor"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 960, height: 620)
        window.setContentSize(NSSize(width: 1240, height: 800))
        window.isReleasedWhenClosed = false
        window.delegate = self

        if !window.setFrameUsingName("ServerMonitorMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("ServerMonitorMainWindow")

        mainWindow = window
        store.handleMainWindowDidShow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc
    func openSettingsWindow(_ sender: Any? = nil) {
        guard let store else { return }
        ensureRegularActivationPolicyIfNeeded()

        if let existing = settingsWindow {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let hostingController = NSHostingController(rootView: SettingsView(store: store))
        hostingController.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: hostingController)
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.title = "设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }

        if closingWindow === mainWindow {
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
            mainWindow = nil
            store?.handleMainWindowDidHide()
        } else if closingWindow === settingsWindow {
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
            settingsWindow = nil
        }

        Task { @MainActor [weak self] in
            await Task.yield()
            self?.hideDockIconIfNoRegularWindowsOpen()
            self?.scheduleMemoryReclaim(delaySeconds: 0.35)
        }
    }

    // MARK: - Dock Policy & Memory Reclamation

    private func ensureRegularActivationPolicyIfNeeded() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    private func hideDockIconIfNoRegularWindowsOpen() {
        guard let store else { return }
        guard store.settings.keepRunningOnWindowClose,
              store.settings.showMenuBarIcon else {
            return
        }
        guard mainWindow == nil && settingsWindow == nil else {
            return
        }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Flushes CoreAnimation transactions, clears transient caches, and returns fragmented
    /// free dirty pages across all malloc zones back to macOS when running idle in the menu bar.
    private func scheduleMemoryReclaim(delaySeconds: Double) {
        memoryReclaimTask?.cancel()
        memoryReclaimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, self != nil else { return }
            URLCache.shared.removeAllCachedResponses()
            CATransaction.flush()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    // MARK: - Standard macOS Main Menu

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 ServerMonitor", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsWindow(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 ServerMonitor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 ServerMonitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (standard shortcuts for TextField / SecureField)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - System Sleep / Wake & Hide / Unhide Observers

    private func registerSystemObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default

        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.store?.handleSystemWillSleep()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.store?.handleSystemDidWake()
            }
        }

        hideObserver = appCenter.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.store?.handleMainWindowDidHide()
            }
        }

        unhideObserver = appCenter.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.mainWindow != nil {
                    self?.store?.handleMainWindowDidShow()
                }
            }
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

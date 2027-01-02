import AppKit
import CoreServices
import Darwin
import Observation
import QuartzCore
import SwiftUI

/// Dual-process launcher using a single `.app` binary:
/// - **Default (Resident Menu Bar Agent)**: Pure AppKit (`NSStatusItem` + `AppKitMenuBarPopoverController`),
///   NEVER initializes SwiftUI, `AttributeGraph`, or Metal -> stays at ~12–16 MB RAM permanently.
/// - **On-Demand UI Worker (`--ui-window` / `--ui-settings`)**: Hosts SwiftUI `MainWindowView` /
///   `SettingsView`. Exits completely when its last window closes so 100% of SwiftUI/Metal/malloc
///   memory is immediately reclaimed by macOS!
@main
enum ServerMonitorLauncher {
    @MainActor
    static func main() {
        // Prevent abrupt SIGPIPE process termination if an ssh/ssh-keygen child exits mid-stdin write.
        signal(SIGPIPE, SIG_IGN)
        AppDelegateHelpers.disableSystemAutoFillHeuristics()
        let args = ProcessInfo.processInfo.arguments
        let isUIWorker = args.contains("--ui-window") || args.contains("--ui-settings")

        let app = NSApplication.shared
        if isUIWorker {
            let delegate = UIAppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
        } else {
            let delegate = AgentAppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }
}

// MARK: - Shared Launch Helpers

private enum AppDelegateHelpers {
    nonisolated static func disableSystemAutoFillHeuristics() {
        UserDefaults.standard.register(defaults: [
            "NSAutoFillHeuristicControllerEnabled": false
        ])
    }

    @MainActor
    static func detectCurrentAppleEventIsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        guard event.eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    static var hasBackgroundLaunchArgument: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--background") || args.contains("--launch-at-login")
    }

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static func parseSelectServerArgument(from arguments: [String]) -> UUID? {
        for arg in arguments where arg.hasPrefix("--select-server=") {
            let raw = String(arg.dropFirst("--select-server=".count))
            if let id = UUID(uuidString: raw) {
                return id
            }
        }
        return nil
    }

    @MainActor
    static func makeStandardMainMenu(settingsTarget: AnyObject?, settingsAction: Selector?, quitAction: Selector) -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 ServerMonitor", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        if let settingsAction {
            let settingsItem = NSMenuItem(title: "设置…", action: settingsAction, keyEquivalent: ",")
            settingsItem.target = settingsTarget
            appMenu.addItem(settingsItem)
            appMenu.addItem(.separator())
        }
        appMenu.addItem(withTitle: "隐藏 ServerMonitor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 ServerMonitor", action: quitAction, keyEquivalent: "q")
        quitItem.target = settingsTarget
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu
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

        NSApp.windowsMenu = windowMenu
        return mainMenu
    }
}

// MARK: - Process 1: Pure-AppKit Resident Menu Bar Agent (~12–16 MB RAM)

@MainActor
final class AgentAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private(set) var store: MonitorStore!

    private struct StatusBarVisualKey: Equatable {
        let hasPinned: Bool
        let isPinnedConnected: Bool
        let statusText: String
    }

    private var statusItem: NSStatusItem?
    private var statusDotView: StatusBarDotView?
    private var lastRenderedStatusKey: StatusBarVisualKey?
    private var popover: NSPopover?
    private var uiProcess: Process?

    private var launchedAsLoginItem: Bool = false
    private var memoryReclaimTask: Task<Void, Never>?

    private nonisolated(unsafe) var sleepObserver: NSObjectProtocol?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcStateObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcLiveObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcQuitObserver: NSObjectProtocol?

    private var isUIProcessActive: Bool {
        uiProcess?.isRunning == true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppDelegateHelpers.disableSystemAutoFillHeuristics()
        if AppDelegateHelpers.detectCurrentAppleEventIsLoginItem() {
            launchedAsLoginItem = true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppDelegateHelpers.detectCurrentAppleEventIsLoginItem() {
            launchedAsLoginItem = true
        }

        let arguments = ProcessInfo.processInfo.arguments
        let demoSelectIndex = MonitorStore.parseDemoSelectIndex(from: arguments)
        let effectiveArguments = demoSelectIndex != nil && !arguments.contains("--demo")
            ? arguments + ["--demo"]
            : arguments
        let settings = AppSettings(launchArguments: effectiveArguments)
        settings.onSettingsDidChange = {
            DualProcessIPC.postStateDidChange()
        }
        store = MonitorStore(
            services: .live(),
            settings: settings,
            initialDemoSelectIndex: demoSelectIndex
        )
        store.onPersistedServersDidChange = {
            DualProcessIPC.postStateDidChange()
        }

        registerObservers()

        guard !AppDelegateHelpers.isRunningUnitTests else {
            return
        }

        // Resident agent process always stays in `.accessory` (never shows a Dock icon)
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }

        syncStatusItemPresenceAndAppearance()
        startStatusBarObservationLoop()

        let shouldStartSilentlyInMenuBar =
            (launchedAsLoginItem || AppDelegateHelpers.hasBackgroundLaunchArgument)
            && store.settings.showMenuBarIcon
            && demoSelectIndex == nil

        store.bootstrap(startsHidden: true)

        if !shouldStartSilentlyInMenuBar {
            launchOrFocusUIProcess(mode: .mainWindow(selecting: nil))
        } else {
            scheduleMemoryReclaim(delaySeconds: 0.4)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !AppDelegateHelpers.isRunningUnitTests else { return false }
        launchOrFocusUIProcess(mode: .mainWindow(selecting: nil))
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        memoryReclaimTask?.cancel()
        if let child = uiProcess, child.isRunning {
            DualProcessIPC.postQuitAll()
            child.terminate()
        }
        store?.terminateAllSessionsImmediately()
    }

    // MARK: - Spawning & Coordinating On-Demand UI Worker Process

    private enum UILaunchMode {
        case mainWindow(selecting: UUID?)
        case settings
    }

    private func launchOrFocusUIProcess(mode: UILaunchMode) {
        if let child = uiProcess, child.isRunning {
            let pid = child.processIdentifier
            activateUIProcess(pid: pid, retryDelaysMs: [80])
            switch mode {
            case .mainWindow(let serverID):
                DualProcessIPC.postOpenMainWindow(selecting: serverID)
            case .settings:
                DualProcessIPC.postOpenSettings()
            }
            closePopoverImmediately()
            return
        }

        guard let executableURL = Bundle.main.executableURL else { return }

        var args: [String] = []
        switch mode {
        case .mainWindow(let serverID):
            args.append("--ui-window")
            if let serverID {
                args.append("--select-server=\(serverID.uuidString)")
            }
        case .settings:
            args.append("--ui-settings")
        }

        let procArgs = ProcessInfo.processInfo.arguments
        if procArgs.contains("--demo") {
            args.append("--demo")
        }
        if let demoSelect = procArgs.first(where: { $0.hasPrefix("--demo-select=") }) {
            args.append(demoSelect)
        }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.uiProcess = nil
                self.store.resumeBackgroundPinnedSessionIfNeeded()
                self.syncStatusItemPresenceAndAppearance()
                self.scheduleMemoryReclaim(delaySeconds: 0.3)
            }
        }

        do {
            // Pause local background SSH so the UI worker holds exclusive connections
            store.pauseAllSessionsForExternalUI()
            try proc.run()
            uiProcess = proc
            // Yield cooperative activation from this clicked menu-bar agent to the new UI process
            // (and re-yield once WindowServer registers the child's regular activation policy).
            activateUIProcess(pid: proc.processIdentifier, retryDelaysMs: [120, 320])
            closePopoverImmediately()
        } catch {
            closePopoverImmediately()
            store.resumeBackgroundPinnedSessionIfNeeded()
        }
    }

    private func activateUIProcess(pid: pid_t, retryDelaysMs: [Int] = []) {
        // Take brief cooperative activation ownership from the user's popover click,
        // then explicitly hand activation to the UI worker process.
        NSApp.activate()
        if let running = NSRunningApplication(processIdentifier: pid) {
            NSApp.yieldActivation(to: running)
            running.activate(options: [.activateAllWindows])
        }

        for delayMs in retryDelaysMs {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self, let child = self.uiProcess, child.isRunning, child.processIdentifier == pid else {
                    return
                }
                if let running = NSRunningApplication(processIdentifier: pid) {
                    NSApp.yieldActivation(to: running)
                    running.activate(options: [.activateAllWindows])
                }
            }
        }
    }

    // MARK: - Status Bar (`NSStatusItem`) & Pure-AppKit Popover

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
                    let dot = StatusBarDotView()
                    dot.isHidden = true
                    button.addSubview(dot)
                    statusDotView = dot
                }
                statusItem = item
                lastRenderedStatusKey = nil
            }
            updateStatusItemButtonVisuals()
        } else {
            closePopoverImmediately()
            statusDotView?.removeFromSuperview()
            statusDotView = nil
            lastRenderedStatusKey = nil
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    private func updateStatusItemButtonVisuals() {
        guard let store, let button = statusItem?.button else { return }

        let pinned = store.explicitlyPinnedServer
        let hasPinned = pinned != nil
        let isPinnedConnected = pinned?.connectionState.isConnected ?? false
        let statusText = store.menuBarStatusText

        let key = StatusBarVisualKey(
            hasPinned: hasPinned,
            isPinnedConnected: isPinnedConnected,
            statusText: statusText
        )
        guard key != lastRenderedStatusKey else { return }
        lastRenderedStatusKey = key

        if hasPinned {
            // Native macOS template cutout icon: macOS automatically tints it pure white
            // on dark menu bars / dark wallpapers and black on light menu bars!
            button.image = MenuBarIconRenderer.templateServerIconWithCutout()
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            let symbol = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor")?
                .withSymbolConfiguration(config)
            symbol?.isTemplate = true
            button.image = symbol
        }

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

        if let dot = statusDotView {
            dot.isHidden = !hasPinned
            if hasPinned {
                dot.dotColor = isPinnedConnected
                    ? NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
                    : NSColor(srgbRed: 0.60, green: 0.62, blue: 0.66, alpha: 1.0)
            }
        }

        layoutStatusDotOverlay(in: button)
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button else { return }
            self.layoutStatusDotOverlay(in: button)
        }
    }

    private func layoutStatusDotOverlay(in button: NSStatusBarButton) {
        guard let dot = statusDotView, !dot.isHidden else { return }
        button.layoutSubtreeIfNeeded()
        let imageRect: NSRect
        if let cell = button.cell as? NSButtonCell {
            imageRect = cell.imageRect(forBounds: button.bounds)
        } else {
            imageRect = NSRect(
                x: (button.bounds.width - 18) * 0.5,
                y: (button.bounds.height - 18) * 0.5,
                width: 18,
                height: 18
            )
        }
        dot.frame = NSRect(
            x: imageRect.minX + 11.25,
            y: imageRect.minY + 11.25,
            width: 5.5,
            height: 5.5
        )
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

        let controller = AppKitMenuBarPopoverController(
            store: store,
            onOpenMainWindow: { [weak self] serverID in
                self?.launchOrFocusUIProcess(mode: .mainWindow(selecting: serverID))
            },
            onOpenSettings: { [weak self] in
                self?.launchOrFocusUIProcess(mode: .settings)
            },
            onReconnectAll: { [weak self] in
                guard let self else { return }
                if self.isUIProcessActive {
                    DualProcessIPC.postReconnectAll()
                } else if self.store.settings.demoModeEnabled {
                    for server in self.store.servers where !server.connectionState.isConnected {
                        self.store.connectServer(id: server.id)
                    }
                } else {
                    self.store.connectAllEnabled()
                }
            },
            onReconnectServer: { [weak self] serverID in
                guard let self else { return }
                if self.isUIProcessActive {
                    DualProcessIPC.postReconnectServer(serverID)
                } else {
                    self.store.reconnectServer(id: serverID)
                }
            },
            onTogglePin: { [weak self] serverID in
                guard let self else { return }
                self.store.togglePinServer(id: serverID)
                if !self.isUIProcessActive {
                    self.store.resumeBackgroundPinnedSessionIfNeeded()
                }
                self.updateStatusItemButtonVisuals()
                (self.popover?.contentViewController as? AppKitMenuBarPopoverController)?.rebuildContent()
            },
            onQuit: {
                DualProcessIPC.postQuitAll()
                NSApplication.shared.terminate(nil)
            }
        )

        pop.contentViewController = controller
        popover = pop
        if isUIProcessActive {
            DualProcessIPC.postPopoverVisibility(isOpen: true)
        }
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
        if isUIProcessActive {
            DualProcessIPC.postPopoverVisibility(isOpen: false)
        }
        (pop.contentViewController as? AppKitMenuBarPopoverController)?.stopLiveRefreshTimer()
        pop.delegate = nil
        pop.contentViewController = nil
        popover = nil
        scheduleMemoryReclaim(delaySeconds: 0.25)
    }

    func popoverDidClose(_ notification: Notification) {
        tearDownPopover()
    }

    // MARK: - Observers & Memory Reclamation

    private func registerObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()

        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store?.handleSystemWillSleep()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isUIProcessActive else { return }
                self.store?.handleSystemDidWake()
            }
        }

        ipcStateObserver = distCenter.addObserver(
            forName: DualProcessIPC.stateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.reloadFromExternalChange(isExternalUIActive: self.isUIProcessActive)
                self.syncStatusItemPresenceAndAppearance()
                (self.popover?.contentViewController as? AppKitMenuBarPopoverController)?.rebuildContent()
            }
        }

        ipcLiveObserver = distCenter.addObserver(
            forName: DualProcessIPC.liveSnapshotNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification),
                  let snapshot = DualProcessIPC.decodeLiveSnapshot(from: notification) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.applyExternalLiveSnapshot(snapshot)
                self.updateStatusItemButtonVisuals()
            }
        }

        ipcQuitObserver = distCenter.addObserver(
            forName: DualProcessIPC.quitAllNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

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

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()
        if let sleepObserver { workspaceCenter.removeObserver(sleepObserver) }
        if let wakeObserver { workspaceCenter.removeObserver(wakeObserver) }
        if let ipcStateObserver { distCenter.removeObserver(ipcStateObserver) }
        if let ipcLiveObserver { distCenter.removeObserver(ipcLiveObserver) }
        if let ipcQuitObserver { distCenter.removeObserver(ipcQuitObserver) }
    }
}

/// Non-interactive colored status dot overlay placed inside the template icon's bottom-right cutout.
private final class StatusBarDotView: NSView {
    var dotColor: NSColor = .systemGreen {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateLayer() {
        layer?.backgroundColor = dotColor.cgColor
        layer?.cornerRadius = bounds.width * 0.5
    }
}

// MARK: - Process 2: On-Demand SwiftUI Main/Settings UI Worker (Exits Cleanly on Last Window Close)

@MainActor
final class UIAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) var store: MonitorStore!
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var liveSyncTimer: Timer?
    private var isAgentPopoverOpen: Bool = false

    private nonisolated(unsafe) var sleepObserver: NSObjectProtocol?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcOpenMainObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcOpenSettingsObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcStateObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcPopoverVisibilityObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcReconnectAllObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcReconnectServerObserver: NSObjectProtocol?
    private nonisolated(unsafe) var ipcQuitObserver: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppDelegateHelpers.disableSystemAutoFillHeuristics()
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = AppDelegateHelpers.makeStandardMainMenu(
            settingsTarget: self,
            settingsAction: #selector(openSettingsWindow(_:)),
            quitAction: #selector(handleQuitAll(_:))
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        let demoSelectIndex = MonitorStore.parseDemoSelectIndex(from: arguments)
        let effectiveArguments = demoSelectIndex != nil && !arguments.contains("--demo")
            ? arguments + ["--demo"]
            : arguments
        let settings = AppSettings(launchArguments: effectiveArguments)
        settings.onSettingsDidChange = {
            DualProcessIPC.postStateDidChange()
        }

        store = MonitorStore(
            services: .live(),
            settings: settings,
            initialDemoSelectIndex: demoSelectIndex
        )
        store.onPersistedServersDidChange = {
            DualProcessIPC.postStateDidChange()
        }

        registerObservers()
        let isSettingsOnly = arguments.contains("--ui-settings") && !arguments.contains("--ui-window")
        store.bootstrap(startsHidden: isSettingsOnly)

        if let targetServerID = AppDelegateHelpers.parseSelectServerArgument(from: arguments) {
            store.selectSidebarItem(.server(targetServerID))
        }

        if isSettingsOnly {
            openSettingsWindow()
        } else {
            openMainWindow()
        }

        if !isSettingsOnly {
            startLiveSnapshotBroadcast()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // If user opted NOT to keep running in the menu bar (or hid the menu bar icon), also quit the resident agent
        if let store, !store.settings.keepRunningOnWindowClose || !store.settings.showMenuBarIcon {
            DualProcessIPC.postQuitAll()
        }
        // Always terminate the UI worker process when its last window closes so 100% of
        // SwiftUI/Metal/malloc memory is returned to macOS!
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        liveSyncTimer?.invalidate()
        liveSyncTimer = nil
        store?.terminateAllSessionsImmediately()
    }

    @objc
    private func handleQuitAll(_ sender: Any?) {
        DualProcessIPC.postQuitAll()
        NSApp.terminate(sender)
    }

    // MARK: - Windows

    func openMainWindow(selecting serverID: UUID? = nil) {
        guard let store else { return }
        if let serverID {
            store.selectSidebarItem(.server(serverID))
        }

        if let existing = mainWindow {
            bringWindowToFront(existing)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.title = "ServerMonitor"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.minSize = NSSize(width: 760, height: 560)
        window.setContentSize(NSSize(width: 1240, height: 800))
        window.isReleasedWhenClosed = false
        window.delegate = self

        if !window.setFrameUsingName("ServerMonitorMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("ServerMonitorMainWindow")

        mainWindow = window
        store.handleMainWindowDidShow()
        if liveSyncTimer == nil {
            startLiveSnapshotBroadcast()
        }
        bringWindowToFront(window)

        // Reinforce persisted sidebar divider width on the backing NSSplitView once SwiftUI mounts it.
        let savedSidebarWidth = CGFloat(store.settings.sidebarWidth)
        DispatchQueue.main.async { [weak window] in
            guard let contentView = window?.contentView,
                  let splitView = Self.findFirstSplitView(in: contentView) else {
                return
            }
            splitView.autosaveName = "ServerMonitorMainSplitView"
            if splitView.subviews.count >= 2 {
                splitView.setPosition(savedSidebarWidth, ofDividerAt: 0)
            }
        }
    }

    private static func findFirstSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView {
            return split
        }
        for child in view.subviews {
            if let found = findFirstSplitView(in: child) {
                return found
            }
        }
        return nil
    }

    @objc
    func openSettingsWindow(_ sender: Any? = nil) {
        guard let store else { return }
        if let existing = settingsWindow {
            bringWindowToFront(existing)
            return
        }

        let hostingController = NSHostingController(rootView: SettingsView(store: store))
        hostingController.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: hostingController)
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.title = "设置"
        window.styleMask = [.titled, .closable, .resizable]
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.minSize = NSSize(width: 560, height: 640)
        window.setContentSize(NSSize(width: 580, height: 690))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        settingsWindow = window
        bringWindowToFront(window)
    }

    private func bringWindowToFront(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate()
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)

        // Re-assert activation shortly after launch once WindowServer completes
        // regular-policy registration for freshly spawned UI worker processes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate()
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        store?.setMainWindowKeyState(true)
        if let window = mainWindow {
            store?.setMainWindowOccluded(!window.occlusionState.contains(.visible))
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        store?.setMainWindowKeyState(false)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        store?.setMainWindowOccluded(!window.occlusionState.contains(.visible))
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }
        if closingWindow === mainWindow {
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
            mainWindow = nil
        } else if closingWindow === settingsWindow {
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
            settingsWindow = nil
        }
    }

    // MARK: - Live Snapshot Mirroring & IPC

    private func startLiveSnapshotBroadcast() {
        liveSyncTimer?.invalidate()
        liveSyncTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let store = self.store else { return }
                if let payload = store.exportLiveSnapshotIfNeeded(fullPopoverPayload: self.isAgentPopoverOpen) {
                    DualProcessIPC.postLiveSnapshot(payload)
                }
            }
        }
        // Push an initial slim snapshot promptly
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, let store = self.store else { return }
            if let payload = store.exportLiveSnapshotIfNeeded(fullPopoverPayload: self.isAgentPopoverOpen) {
                DualProcessIPC.postLiveSnapshot(payload)
            }
        }
    }

    private func registerObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()

        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store?.handleSystemWillSleep()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store?.handleSystemDidWake()
            }
        }

        ipcOpenMainObserver = distCenter.addObserver(
            forName: DualProcessIPC.openMainWindowNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            let serverID = (notification.userInfo?[DualProcessIPC.serverIDKey] as? String).flatMap(UUID.init(uuidString:))
            Task { @MainActor [weak self] in
                self?.openMainWindow(selecting: serverID)
            }
        }

        ipcOpenSettingsObserver = distCenter.addObserver(
            forName: DualProcessIPC.openSettingsNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor [weak self] in
                self?.openSettingsWindow()
            }
        }

        ipcStateObserver = distCenter.addObserver(
            forName: DualProcessIPC.stateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor [weak self] in
                self?.store?.reloadFromExternalChange(isExternalUIActive: false)
            }
        }

        ipcPopoverVisibilityObserver = distCenter.addObserver(
            forName: DualProcessIPC.popoverVisibilityNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            let isOpen = (notification.userInfo?[DualProcessIPC.isOpenKey] as? Bool) ?? false
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAgentPopoverOpen = isOpen
                if isOpen, let store = self.store {
                    DualProcessIPC.postLiveSnapshot(store.exportLiveSnapshot())
                }
            }
        }

        ipcReconnectAllObserver = distCenter.addObserver(
            forName: DualProcessIPC.reconnectAllNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor [weak self] in
                guard let store = self?.store else { return }
                if store.settings.demoModeEnabled {
                    for server in store.servers where !server.connectionState.isConnected {
                        store.connectServer(id: server.id)
                    }
                } else {
                    store.connectAllEnabled()
                }
            }
        }

        ipcReconnectServerObserver = distCenter.addObserver(
            forName: DualProcessIPC.reconnectServerNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard !DualProcessIPC.isFromSelf(notification),
                  let raw = notification.userInfo?[DualProcessIPC.serverIDKey] as? String,
                  let id = UUID(uuidString: raw) else {
                return
            }
            Task { @MainActor [weak self] in
                self?.store?.reconnectServer(id: id)
            }
        }

        ipcQuitObserver = distCenter.addObserver(
            forName: DualProcessIPC.quitAllNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard !DualProcessIPC.isFromSelf(notification) else { return }
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()
        if let sleepObserver { workspaceCenter.removeObserver(sleepObserver) }
        if let wakeObserver { workspaceCenter.removeObserver(wakeObserver) }
        if let ipcOpenMainObserver { distCenter.removeObserver(ipcOpenMainObserver) }
        if let ipcOpenSettingsObserver { distCenter.removeObserver(ipcOpenSettingsObserver) }
        if let ipcStateObserver { distCenter.removeObserver(ipcStateObserver) }
        if let ipcPopoverVisibilityObserver { distCenter.removeObserver(ipcPopoverVisibilityObserver) }
        if let ipcReconnectAllObserver { distCenter.removeObserver(ipcReconnectAllObserver) }
        if let ipcReconnectServerObserver { distCenter.removeObserver(ipcReconnectServerObserver) }
        if let ipcQuitObserver { distCenter.removeObserver(ipcQuitObserver) }
    }
}

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ServerMonitor

@Suite("Offscreen UI Layout & Visual Snapshot Tests", .serialized)
@MainActor
struct UILayoutAndSnapshotTests {
    // MARK: - Helpers

    private static var snapshotDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["SM_SNAPSHOT_DIR"], !raw.isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeDemoStore(selectSecondServer: Bool = false) -> (store: MonitorStore, suiteName: String) {
        let suiteName = "test.servermonitor.ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults, launchArguments: ["ServerMonitor", "--demo"])
        let services = MonitorServices(
            configStore: StubServerConfigStore(),
            keychainStore: StubKeychainStore(),
            sshConfigImporter: StubSSHConfigImporter(),
            hostKeyVerifier: StubHostKeyVerifier(),
            sessionFactory: StubSSHSessionFactory()
        )
        let store = MonitorStore(services: services, settings: settings)
        store.bootstrap(startsHidden: false)
        // Pin the second server (Ubuntu with Intel iGPU + Docker containers) for rich UI coverage
        if store.servers.count > 1 {
            store.settings.pinnedMenuBarServerID = store.servers[1].id
            if selectSecondServer {
                store.selectSidebarItem(.server(store.servers[1].id))
            }
        }
        return (store, suiteName)
    }

    private func cleanupStore(_ store: MonitorStore, suiteName: String) {
        store.terminateAllSessionsImmediately()
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    /// Hosts a SwiftUI view inside an offscreen borderless/titled `NSWindow`, pumps the runloop so
    /// SwiftUI layout & `.onGeometryChange` settle, executes assertions, and optionally saves a PNG snapshot.
    private func renderHostedView<V: View>(
        _ view: V,
        size: CGSize,
        snapshotName: String? = nil,
        verify: (NSWindow, NSView) throws -> Void = { _, _ in }
    ) throws {
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hostingView
        window.setContentSize(size)
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()

        // Allow SwiftUI `.onAppear` and `.onGeometryChange` to propagate on the main runloop
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
        }

        try verify(window, hostingView)

        if let snapshotName, let dir = Self.snapshotDirectory {
            try saveSnapshot(of: hostingView, to: dir.appendingPathComponent("\(snapshotName).png"))
        }

        window.orderOut(nil)
        window.contentView = nil
    }

    private func saveSnapshot(of view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            Issue.record("Failed to allocate bitmapImageRep for \(url.lastPathComponent)")
            return
        }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url, options: .atomic)
    }

    /// Recursively collects subviews of a specific `NSView` subclass.
    private func findDescendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for child in root.subviews {
            result.append(contentsOf: findDescendants(of: type, in: child))
        }
        return result
    }

    /// Checks that no non-clipping direct content subview overflows horizontally past `maxWidth`.
    private func assertNoHorizontalOverflow(in root: NSView, maxWidth: CGFloat, tolerance: CGFloat = 2.0, context: String) {
        let rootBounds = root.bounds
        #expect(rootBounds.width <= maxWidth + tolerance, "\(context): root width \(rootBounds.width) exceeds \(maxWidth)")
        for child in root.subviews {
            guard !child.isHidden else { continue }
            let frameInRoot = child.convert(child.bounds, to: root)
            #expect(frameInRoot.maxX <= maxWidth + tolerance, "\(context): subview \(type(of: child)) maxX \(frameInRoot.maxX) exceeds \(maxWidth)")
        }
    }

    // MARK: - 1. Overview Wall & MainWindow Split Layout

    @Test("OverviewWallView lays out cleanly across narrow and wide widths and remains hit-testable")
    func overviewWallResponsiveAndHitTestable() throws {
        let (store, suiteName) = makeDemoStore()
        defer { cleanupStore(store, suiteName: suiteName) }

        // Narrow MainWindow (Sidebar + Overview)
        try renderHostedView(
            MainWindowView(store: store) { runtime in
                ServerDetailView(runtime: runtime, store: store)
            },
            size: CGSize(width: 820, height: 680),
            snapshotName: "main_overview_narrow_820x680"
        ) { _, root in
            assertNoHorizontalOverflow(in: root, maxWidth: 820, context: "MainWindow narrow")
        }

        // Wide MainWindow (Sidebar + Overview 2-3 column card grid)
        try renderHostedView(
            MainWindowView(store: store) { runtime in
                ServerDetailView(runtime: runtime, store: store)
            },
            size: CGSize(width: 1280, height: 800),
            snapshotName: "main_overview_wide_1280x800"
        ) { _, root in
            assertNoHorizontalOverflow(in: root, maxWidth: 1280, context: "MainWindow wide")
            // Hit-test over card area should hit a view (never nil)
            let hit = root.hitTest(NSPoint(x: 520, y: 420))
            #expect(hit != nil, "Overview card region should remain hit-testable")
        }
    }

    // MARK: - 2. ServerDetailView (Narrow / Medium / Wide Bento with GPU & Containers)

    @Test("ServerDetailView adapts across narrow, medium, and wide breakpoints without horizontal clipping")
    func serverDetailResponsiveBreakpoints() throws {
        let (store, suiteName) = makeDemoStore(selectSecondServer: true)
        defer { cleanupStore(store, suiteName: suiteName) }

        let runtime = try #require(store.servers.dropFirst().first)
        #expect(runtime.latestSnapshot?.gpus.hasGPU == true)
        #expect(runtime.latestSnapshot?.containers.containers.isEmpty == false)

        let sizes: [(String, CGSize)] = [
            ("detail_narrow_720x1200", CGSize(width: 720, height: 1200)),
            ("detail_medium_920x1100", CGSize(width: 920, height: 1100)),
            ("detail_wide_1360x1050", CGSize(width: 1360, height: 1050))
        ]

        for (name, size) in sizes {
            try renderHostedView(
                ServerDetailView(runtime: runtime, store: store),
                size: size,
                snapshotName: name
            ) { _, root in
                assertNoHorizontalOverflow(in: root, maxWidth: size.width, context: name)
                let centerHit = root.hitTest(NSPoint(x: size.width * 0.5, y: size.height * 0.5))
                #expect(centerHit != nil, "\(name): detail view center should be hit-testable")
            }
        }
    }

    // MARK: - 3. ContainerModuleView Narrow Width Overflow Guard

    @Test("ContainerModuleView stays strictly within bounds from tight (440pt) to wide (960pt)")
    func containerModuleNoOverflowAtTightWidth() throws {
        let (store, suiteName) = makeDemoStore(selectSecondServer: true)
        defer { cleanupStore(store, suiteName: suiteName) }

        let summary = try #require(store.servers.dropFirst().first?.latestSnapshot?.containers)
        #expect(summary.containers.count >= 4)

        for width in [CGFloat(440), CGFloat(600), CGFloat(920)] {
            let snapName = width == 440 ? "container_tight_440" : nil
            try renderHostedView(
                ContainerModuleView(summary: summary)
                    .padding(12)
                    .frame(width: width),
                size: CGSize(width: width, height: 420),
                snapshotName: snapName
            ) { _, root in
                let fitting = root.fittingSize
                #expect(
                    fitting.width <= width + 2,
                    "ContainerModuleView fitting width \(fitting.width) overflowed container width \(width)"
                )
                assertNoHorizontalOverflow(in: root, maxWidth: width, context: "ContainerModuleView w=\(Int(width))")
            }
        }
    }

    // MARK: - 4. SettingsView Default Size & All 3 Tabs

    @Test("SettingsView fits cleanly inside default 580x620 window across all 3 tabs without overflow")
    func settingsViewDefaultSizeAndAllTabs() throws {
        let (store, suiteName) = makeDemoStore()
        defer { cleanupStore(store, suiteName: suiteName) }

        let targetSize = CGSize(width: 580, height: 620)
        let tabs: [(SettingsView.Tab, String)] = [
            (.general, "settings_tab0_general"),
            (.displayAndNetwork, "settings_tab1_display"),
            (.menuBar, "settings_tab2_menubar")
        ]

        for (tab, snapName) in tabs {
            try renderHostedView(
                SettingsView(store: store, initialTab: tab),
                size: targetSize,
                snapshotName: snapName
            ) { _, root in
                let fitting = root.fittingSize
                #expect(fitting.width <= targetSize.width + 4, "\(snapName): width \(fitting.width) exceeds default \(targetSize.width)")
                #expect(fitting.height <= targetSize.height + 4, "\(snapName): height \(fitting.height) exceeds default \(targetSize.height)")
            }
        }
    }

    // MARK: - 5. Pure AppKit Menu Bar Popover Layout & Digest Deduplication

    @Test("AppKitMenuBarPopoverController fits fixed 376pt width, has zero horizontal overflow, and deduplicates unchanged rebuilds")
    func menuBarPopoverLayoutAndDigestDedup() throws {
        let (store, suiteName) = makeDemoStore()
        defer { cleanupStore(store, suiteName: suiteName) }

        let controller = AppKitMenuBarPopoverController(
            store: store,
            onOpenMainWindow: { _ in },
            onOpenSettings: {},
            onReconnectAll: {},
            onReconnectServer: { _ in },
            onTogglePin: { _ in },
            onQuit: {}
        )

        let view = controller.view
        let preferred = controller.preferredContentSize
        #expect(preferred.width == 376)
        #expect(preferred.height >= 220 && preferred.height <= 720)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: preferred),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = view
        window.setContentSize(preferred)
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()

        // Verify zero horizontal overflow across all AppKit subviews in the popover
        func checkSubtree(_ node: NSView) {
            for child in node.subviews {
                guard !child.isHidden else { continue }
                let frameInRoot = child.convert(child.bounds, to: view)
                #expect(
                    frameInRoot.maxX <= 376 + 1.5,
                    "Popover subview \(type(of: child)) maxX=\(frameInRoot.maxX) exceeds 376pt"
                )
                checkSubtree(child)
            }
        }
        checkSubtree(view)

        // Verify PopoverRenderDigest skips redundant rebuild when state is unchanged
        let stacksBefore = findDescendants(of: NSStackView.self, in: view)
        let firstBodyChildBefore = stacksBefore.count > 1 ? ObjectIdentifier(stacksBefore[1].arrangedSubviews.first!) : nil
        controller.rebuildContent(force: false)
        let stacksAfter = findDescendants(of: NSStackView.self, in: view)
        let firstBodyChildAfter = stacksAfter.count > 1 ? ObjectIdentifier(stacksAfter[1].arrangedSubviews.first!) : nil
        #expect(firstBodyChildBefore != nil)
        #expect(firstBodyChildBefore == firstBodyChildAfter, "Unchanged digest must skip body rebuild")

        if let dir = Self.snapshotDirectory {
            try saveSnapshot(of: view, to: dir.appendingPathComponent("popover_pinned_376.png"))
        }

        window.orderOut(nil)
        window.contentView = nil
    }

    // MARK: - 6. Live Resize Frame-Time Profiler (opt-in via SM_BENCH_RESIZE=1)

    @Test("Profiles per-frame live resize latency across Detail modules")
    func profileDetailLiveResize() throws {
        guard ProcessInfo.processInfo.environment["SM_BENCH_RESIZE"] == "1" else { return }

        let (store, suiteName) = makeDemoStore(selectSecondServer: true)
        defer { cleanupStore(store, suiteName: suiteName) }
        let runtime = try #require(store.servers.dropFirst().first)
        let snapshot = try #require(runtime.latestSnapshot)
        let history = runtime.history.suffix(for: .fiveMinutes, relativeTo: runtime.lastUpdated ?? Date())
        let refDate = runtime.lastUpdated ?? Date()

        func bench<V: View>(_ label: String, _ view: V, startSize: CGSize = CGSize(width: 1180, height: 860)) {
            let hosting = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: startSize),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.setContentSize(startSize)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            let frames = 30
            let t0 = CFAbsoluteTimeGetCurrent()
            for i in 1...frames {
                let sz = CGSize(width: startSize.width + CGFloat(i * 4), height: startSize.height + CGFloat(i * 2))
                window.setContentSize(sz)
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let perFrame = elapsedMs / Double(frames)
            print(String(format: "[RESIZE_BENCH] %-28s total=%6.1fms  avg=%5.2fms/frame", (label as NSString).utf8String!, elapsedMs, perFrame))
            window.orderOut(nil)
            window.contentView = nil
        }

        bench("OverviewWallView", OverviewWallView(store: store))
        bench("MainWindow + Detail (full)", MainWindowView(store: store) { rt in ServerDetailView(runtime: rt, store: store) })
        bench("ServerDetailView (full)", ServerDetailView(runtime: runtime, store: store))
        bench("8x liquidGlassCard empty", VStack(spacing: 8) { ForEach(0..<8, id: \.self) { _ in Color.clear.frame(height: 80).liquidGlassCard(cornerRadius: 16) } }.padding(12))
        bench("8x plain card empty", VStack(spacing: 8) { ForEach(0..<8, id: \.self) { _ in RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.05)).frame(height: 80) } }.padding(12))
        bench("1x LightweightChart", LightweightTimeSeriesChart(history: history, xDomain: DetailDashboardHelpers.chartXDomain(referenceDate: refDate, range: .fiveMinutes), fixedYMax: 100, timeRange: .fiveMinutes, yLabelWidth: 34, yLabel: { "\(Int($0))%" }, series: [LightweightChartSeries(color: .blue, fillTopOpacity: 0.22, value: \.cpuTotal), LightweightChartSeries(color: .cyan, value: \.cpuUser)]) { _ in EmptyView() }.frame(height: 120))
        bench("BasicInfoHeaderView", BasicInfoHeaderView(runtime: runtime, store: store))
        bench("CpuModuleView", CpuModuleView(cpu: snapshot.cpu, staticInfo: runtime.staticInfo, history: history, timeRange: .fiveMinutes, referenceDate: refDate, isCompactColumn: true))
        bench("MemoryModuleView", MemoryModuleView(memory: snapshot.memory, history: history, timeRange: .fiveMinutes, referenceDate: refDate))
        bench("NetworkModuleView", NetworkModuleView(serverID: runtime.id, network: snapshot.network, history: history, timeRange: .fiveMinutes, speedUnit: .bytesPerSec, defaultShowVirtual: false, referenceDate: refDate, isCompactColumn: true))
        bench("DiskModuleView", DiskModuleView(mounts: snapshot.diskMounts, diskIO: snapshot.diskIO, history: history, timeRange: .fiveMinutes, defaultShowAllMounts: false, referenceDate: refDate, isWideLayout: false))
        bench("ProcessThreadModuleView", ProcessThreadModuleView(summary: snapshot.processSummary, processes: snapshot.topProcesses))
        bench("GPUModuleView", GPUModuleView(summary: snapshot.gpus, history: history, timeRange: .fiveMinutes, referenceDate: refDate))
        bench("ContainerModuleView", ContainerModuleView(summary: snapshot.containers))
    }
}

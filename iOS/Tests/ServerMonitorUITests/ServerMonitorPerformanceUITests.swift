import XCTest

/// Automated real-device XCUITest suite that drives ServerMonitor directly on screen
/// using safe `--demo` launch arguments (never mutates persisted user servers or settings)
/// and measures real 120Hz scrolling hitch rate, CPU, and physical memory via Apple XCTMetrics.
@MainActor
final class ServerMonitorPerformanceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchDemoApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        return app
    }

    /// End-to-end automated interaction smoke test across all 3 tabs and both Detail segments.
    func testEndToEndNavigationAndInteractionFlows() {
        let app = launchDemoApp()

        let table = app.tables["server.list.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 5), "Server list table should appear in demo mode")
        XCTAssertGreaterThanOrEqual(table.cells.count, 1, "Demo mode should display sample servers")

        // 1. Push into first server detail
        table.cells.element(boundBy: 0).tap()

        let overviewScroll = app.scrollViews["detail.overview.scroll"]
        XCTAssertTrue(overviewScroll.waitForExistence(timeout: 4), "Overview dashboard scroll view should appear")

        // 2. Toggle CPU per-core expansion and scroll down/up
        let coresToggle = app.buttons["detail.cpu.cores.toggle"]
        if coresToggle.waitForExistence(timeout: 2) {
            coresToggle.tap()
            overviewScroll.swipeUp()
            overviewScroll.swipeDown()
            coresToggle.tap()
        }

        // 3. Switch to 「进程与容器」 segment and toggle process sort
        let segment = app.segmentedControls["detail.segment"]
        XCTAssertTrue(segment.exists)
        segment.buttons["进程与容器"].tap()

        let procScroll = app.scrollViews["detail.proc.scroll"]
        XCTAssertTrue(procScroll.waitForExistence(timeout: 3), "Processes & Containers scroll view should appear")

        let memSortButton = app.buttons["按内存"]
        if memSortButton.exists {
            memSortButton.tap()
        }
        procScroll.swipeUp()
        procScroll.swipeDown()

        // Switch back to overview and pop back to list
        segment.buttons["概览监控"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(table.waitForExistence(timeout: 3))

        // 4. Visit Tab 2 (容器), Tab 3 (SSH 密钥), and Tab 4 (设置 -> 已信任主机)
        app.tabBars.buttons["容器"].tap()
        let containerTable = app.tables["container.list.table"]
        XCTAssertTrue(containerTable.waitForExistence(timeout: 4), "Containers list table should appear in demo mode")
        XCTAssertGreaterThanOrEqual(containerTable.cells.count, 1, "Demo mode should display containers")

        // Open first container detail, toggle Live Logs, then switch back to Detail & pop
        containerTable.cells.element(boundBy: 0).tap()
        let liveLogsBtn = app.segmentedControls.buttons["实时日志"]
        if liveLogsBtn.waitForExistence(timeout: 3) {
            liveLogsBtn.tap()
            Thread.sleep(forTimeInterval: 1.0)
            app.segmentedControls.buttons["详细信息"].tap()
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(containerTable.waitForExistence(timeout: 3))

        app.tabBars.buttons["SSH 密钥"].tap()
        app.tabBars.buttons["设置"].tap()

        let knownHostsCell = app.cells.staticTexts["已信任主机（Known Hosts）"]
        if knownHostsCell.waitForExistence(timeout: 2) {
            knownHostsCell.tap()
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        app.tabBars.buttons["服务器"].tap()
        XCTAssertTrue(table.waitForExistence(timeout: 3))
    }

    /// Automated CPU, Physical Memory, and 120Hz scrolling benchmark for the new top-level Containers tab,
    /// Container Detail inspect view, and real-time Live Logs streaming + tab switching.
    func testContainersTabAndLiveLogsPerformance() {
        let app = launchDemoApp()

        app.tabBars.buttons["容器"].tap()
        let containerTable = app.tables["container.list.table"]
        XCTAssertTrue(containerTable.waitForExistence(timeout: 5), "Containers list table should appear")
        XCTAssertGreaterThanOrEqual(containerTable.cells.count, 1)

        let metrics: [XCTMetric] = [
            XCTOSSignpostMetric.scrollingAndDecelerationMetric,
            XCTCPUMetric(application: app),
            XCTMemoryMetric(application: app)
        ]

        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: metrics, options: options) {
            containerTable.swipeUp(velocity: .fast)
            containerTable.swipeDown(velocity: .fast)
            containerTable.cells.element(boundBy: 0).tap()

            let liveLogsBtn = app.segmentedControls.buttons["实时日志"]
            if liveLogsBtn.waitForExistence(timeout: 3) {
                liveLogsBtn.tap()
                Thread.sleep(forTimeInterval: 1.5)
                app.segmentedControls.buttons["详细信息"].tap()
                Thread.sleep(forTimeInterval: 0.4)
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            _ = containerTable.waitForExistence(timeout: 3)
        }
    }

    /// Automated 120Hz ProMotion scrolling & live-refresh telemetry benchmark on real hardware.
    /// Measures Hitch Time Ratio (ms/s), CPU time, and Physical Memory peak while flinging
    /// the live-updating Server Detail dashboard.
    func testDetailDashboard120HzScrollPerformance() {
        let app = launchDemoApp()
        let table = app.tables["server.list.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        table.cells.element(boundBy: 0).tap()

        let overviewScroll = app.scrollViews["detail.overview.scroll"]
        XCTAssertTrue(overviewScroll.waitForExistence(timeout: 4))

        let metrics: [XCTMetric] = [
            XCTOSSignpostMetric.scrollingAndDecelerationMetric,
            XCTCPUMetric(application: app),
            XCTMemoryMetric(application: app)
        ]

        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: metrics, options: options) {
            overviewScroll.swipeUp(velocity: .fast)
            overviewScroll.swipeDown(velocity: .fast)
        }
    }

    /// Automated 120Hz scrolling telemetry for Segment 2 (Docker containers + Top 20 processes).
    func testProcessesAndContainers120HzScrollPerformance() {
        let app = launchDemoApp()
        let table = app.tables["server.list.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        table.cells.element(boundBy: 0).tap()

        let segment = app.segmentedControls["detail.segment"]
        XCTAssertTrue(segment.waitForExistence(timeout: 4))
        segment.buttons["进程与容器"].tap()

        let procScroll = app.scrollViews["detail.proc.scroll"]
        XCTAssertTrue(procScroll.waitForExistence(timeout: 4))

        let metrics: [XCTMetric] = [
            XCTOSSignpostMetric.scrollingAndDecelerationMetric,
            XCTCPUMetric(application: app),
            XCTMemoryMetric(application: app)
        ]

        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: metrics, options: options) {
            procScroll.swipeUp(velocity: .fast)
            procScroll.swipeDown(velocity: .fast)
        }
    }
}

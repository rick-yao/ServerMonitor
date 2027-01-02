import XCTest

/// Strictly READ-ONLY automated XCUITest suite running against the user's REAL persisted servers,
/// real iOS Keychain credentials, real TOFU known_hosts, and live `swift-nio-ssh` connections.
/// Never modifies, edits, deletes servers, or touches SSH keys/settings.
@MainActor
final class RealServerPerformanceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchRealApp() -> XCUIApplication {
        let app = XCUIApplication()
        // No --demo argument: loads real persisted servers & establishes live SSH sessions.
        app.launch()
        return app
    }

    /// Measures real-world 120Hz scrolling, CPU, and Physical Memory on the user's real live server Overview.
    func testRealServerOverview120HzScrollPerformance() {
        let app = launchRealApp()

        let table = app.tables["server.list.table"]
        XCTAssertTrue(
            table.waitForExistence(timeout: 8),
            "未检测到已配置的真实服务器列表（请确认手机上已添加至少一台服务器）"
        )
        XCTAssertGreaterThanOrEqual(table.cells.count, 1, "真实服务器列表为空")

        // Give live SSH sessions a moment to complete handshake & deliver first real metric frame
        Thread.sleep(forTimeInterval: 3.0)

        // Tap first real server (strictly read-only)
        table.cells.element(boundBy: 0).tap()

        let overviewScroll = app.scrollViews["detail.overview.scroll"]
        XCTAssertTrue(overviewScroll.waitForExistence(timeout: 5))

        // Wait briefly so real charts accumulate live SSH frames
        Thread.sleep(forTimeInterval: 2.0)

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

    /// Measures real-world 120Hz scrolling, CPU, and Physical Memory on Segment 2 (Processes & Containers)
    /// while live SSH metrics stream in from the user's real server.
    func testRealServerProcessesAndContainers120HzScrollPerformance() {
        let app = launchRealApp()

        let table = app.tables["server.list.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(table.cells.count, 1)

        Thread.sleep(forTimeInterval: 3.0)
        table.cells.element(boundBy: 0).tap()

        let segment = app.segmentedControls["detail.segment"]
        XCTAssertTrue(segment.waitForExistence(timeout: 5))
        segment.buttons["进程与容器"].tap()

        let procScroll = app.scrollViews["detail.proc.scroll"]
        XCTAssertTrue(procScroll.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.5)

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

    /// Strictly READ-ONLY real-world benchmark on the top-level 「容器」 Tab, real `docker/podman inspect`,
    /// and real `logs --follow` streaming over multiplexed `swift-nio-ssh` subchannels.
    /// Never invokes start / stop / restart.
    func testRealServerContainersTabAndLiveLogsPerformance() {
        let app = launchRealApp()

        let serverTable = app.tables["server.list.table"]
        XCTAssertTrue(serverTable.waitForExistence(timeout: 8), "真实服务器列表未出现")

        // Wait for live SSH sessions to connect and receive first real container snapshot
        Thread.sleep(forTimeInterval: 4.0)

        app.tabBars.buttons["容器"].tap()
        let containerTable = app.tables["container.list.table"]
        XCTAssertTrue(
            containerTable.waitForExistence(timeout: 8),
            "未检测到真实容器列表（请确认至少一台已连接服务器运行了 Docker / Podman）"
        )
        XCTAssertGreaterThanOrEqual(containerTable.cells.count, 1, "真实容器列表为空")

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

            // Tap first real container (read-only detail inspect + live logs)
            containerTable.cells.element(boundBy: 0).tap()

            let liveLogsBtn = app.segmentedControls.buttons["实时日志"]
            if liveLogsBtn.waitForExistence(timeout: 4) {
                // Wait briefly for real inspect to finish, then switch to Live Logs
                Thread.sleep(forTimeInterval: 1.0)
                liveLogsBtn.tap()
                Thread.sleep(forTimeInterval: 2.0)
                // Switch back to Detail (verifies log stream teardown & zero hitch)
                app.segmentedControls.buttons["详细信息"].tap()
                Thread.sleep(forTimeInterval: 0.5)
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            _ = containerTable.waitForExistence(timeout: 4)
        }
    }
}

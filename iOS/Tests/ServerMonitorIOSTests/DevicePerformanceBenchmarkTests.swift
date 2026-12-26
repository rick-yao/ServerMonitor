import Darwin
import Foundation
import ServerMonitorCore
import UIKit
import XCTest
@testable import ServerMonitor

@MainActor
final class DevicePerformanceBenchmarkTests: XCTestCase {
    private struct MemorySnapshot {
        let physFootprintMB: Double
        let mallocInUseMB: Double
        let mallocBlocks: UInt64
    }

    private func captureMemory() -> MemorySnapshot {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        let physMB = (kr == KERN_SUCCESS) ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : 0

        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let inUseMB = Double(stats.size_in_use) / (1024.0 * 1024.0)
        return MemorySnapshot(
            physFootprintMB: physMB,
            mallocInUseMB: inUseMB,
            mallocBlocks: UInt64(stats.blocks_in_use)
        )
    }

    private func threadCPUMs() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    }

    /// Drives the real UIKit Overview Dashboard (including 3 LiveAreaChartViews, 16-core CPU,
    /// Memory, Network, Disk, GPU) + Processes/Containers screen for 120 live ticks on real hardware
    /// and prints exact CPU time, per-tick ms, phys_footprint, and malloc block/byte churn.
    func testDashboardAndProcessLiveTickPerformance() {
        let states = PreviewFixtures.makeDemoRuntimeStates()
        guard let runtime = states.first else {
            return XCTFail("No demo runtime state available")
        }

        // Pre-fill full 15-minute (900-point) history ring buffer
        let baseDate = Date()
        for i in 0..<900 {
            let ts = baseDate.addingTimeInterval(Double(i - 900))
            let snap = PreviewFixtures.makeDebianSnapshot(at: ts, tick: i)
            runtime.applySnapshot(snap, point: snap.toTimeSeriesPoint(includeVirtualNetwork: false))
        }

        let overview = ServerOverviewDashboardView(frame: CGRect(x: 0, y: 0, width: 430, height: 1400))
        let procView = ServerProcessesContainersView(frame: CGRect(x: 0, y: 0, width: 430, height: 1400))

        // Warmup layout pass
        let warmSnap = PreviewFixtures.makeDebianSnapshot(at: baseDate, tick: 901)
        let warmPoints = runtime.history.suffix(for: .fifteenMinutes, relativeTo: baseDate)
        overview.update(
            config: runtime.config,
            connectionState: .connected,
            staticInfo: runtime.staticInfo,
            snapshot: warmSnap,
            historyPoints: warmPoints,
            speedUnit: .bytesPerSec,
            includeVirtualNetwork: false,
            showAllDiskMounts: false
        )
        overview.layoutIfNeeded()
        procView.update(snapshot: warmSnap)
        procView.layoutIfNeeded()

        let ticks = 120
        let memBeforeOverview = captureMemory()
        let cpuStartOverview = threadCPUMs()
        let wallStartOverview = CFAbsoluteTimeGetCurrent()

        for tick in 0..<ticks {
            autoreleasepool {
                let now = baseDate.addingTimeInterval(Double(tick + 1))
                let snap = PreviewFixtures.makeDebianSnapshot(at: now, tick: 902 + tick)
                runtime.applySnapshot(snap, point: snap.toTimeSeriesPoint(includeVirtualNetwork: false))
                let points = runtime.history.suffix(for: .fifteenMinutes, relativeTo: now)
                overview.update(
                    config: runtime.config,
                    connectionState: .connected,
                    staticInfo: runtime.staticInfo,
                    snapshot: snap,
                    historyPoints: points,
                    speedUnit: .bytesPerSec,
                    includeVirtualNetwork: false,
                    showAllDiskMounts: false
                )
                overview.setNeedsLayout()
                overview.layoutIfNeeded()
            }
        }

        let overviewWallMs = (CFAbsoluteTimeGetCurrent() - wallStartOverview) * 1000.0
        let overviewCPUMs = threadCPUMs() - cpuStartOverview
        let memAfterOverview = captureMemory()

        let memBeforeProc = captureMemory()
        let cpuStartProc = threadCPUMs()
        let wallStartProc = CFAbsoluteTimeGetCurrent()

        for tick in 0..<ticks {
            autoreleasepool {
                let now = baseDate.addingTimeInterval(Double(200 + tick))
                let snap = PreviewFixtures.makeDebianSnapshot(at: now, tick: 1100 + tick)
                procView.update(snapshot: snap)
                procView.setNeedsLayout()
                procView.layoutIfNeeded()
            }
        }

        let procWallMs = (CFAbsoluteTimeGetCurrent() - wallStartProc) * 1000.0
        let procCPUMs = threadCPUMs() - cpuStartProc
        let memAfterProc = captureMemory()

        // Measure 120 ServerCompactCell live updates
        let cell = ServerCompactCell(style: .default, reuseIdentifier: ServerCompactCell.reuseIdentifier)
        cell.frame = CGRect(x: 0, y: 0, width: 398, height: 68)
        let settings = AppSettings()
        let cpuStartCell = threadCPUMs()
        for tick in 0..<ticks {
            autoreleasepool {
                let now = baseDate.addingTimeInterval(Double(400 + tick))
                let snap = PreviewFixtures.makeDebianSnapshot(at: now, tick: 1300 + tick)
                runtime.applySnapshot(snap, point: snap.toTimeSeriesPoint(includeVirtualNetwork: false))
                cell.configure(with: runtime, settings: settings)
                cell.layoutIfNeeded()
            }
        }
        let cellCPUMs = threadCPUMs() - cpuStartCell

        print("""
        === DEVICE PERF BENCHMARK (ticks=\(ticks)) ===
        [Overview 120 ticks] wall=\(String(format: "%.2f", overviewWallMs))ms cpu=\(String(format: "%.2f", overviewCPUMs))ms perTick=\(String(format: "%.3f", overviewCPUMs / Double(ticks)))ms
        [Overview Memory]    phys: \(String(format: "%.2f", memBeforeOverview.physFootprintMB))MB -> \(String(format: "%.2f", memAfterOverview.physFootprintMB))MB (delta \(String(format: "%+.2f", memAfterOverview.physFootprintMB - memBeforeOverview.physFootprintMB))MB) | mallocInUse: \(String(format: "%.2f", memBeforeOverview.mallocInUseMB))MB -> \(String(format: "%.2f", memAfterOverview.mallocInUseMB))MB | blocks: \(memBeforeOverview.mallocBlocks) -> \(memAfterOverview.mallocBlocks)
        [Proc/Docker 120t]   wall=\(String(format: "%.2f", procWallMs))ms cpu=\(String(format: "%.2f", procCPUMs))ms perTick=\(String(format: "%.3f", procCPUMs / Double(ticks)))ms
        [Proc/Docker Memory] phys: \(String(format: "%.2f", memBeforeProc.physFootprintMB))MB -> \(String(format: "%.2f", memAfterProc.physFootprintMB))MB (delta \(String(format: "%+.2f", memAfterProc.physFootprintMB - memBeforeProc.physFootprintMB))MB) | mallocInUse: \(String(format: "%.2f", memBeforeProc.mallocInUseMB))MB -> \(String(format: "%.2f", memAfterProc.mallocInUseMB))MB | blocks: \(memBeforeProc.mallocBlocks) -> \(memAfterProc.mallocBlocks)
        [CompactCell 120t]   cpu=\(String(format: "%.2f", cellCPUMs))ms perTick=\(String(format: "%.3f", cellCPUMs / Double(ticks)))ms
        =============================================
        """)
    }
}

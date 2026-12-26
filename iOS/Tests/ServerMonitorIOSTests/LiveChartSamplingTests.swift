import XCTest
@testable import ServerMonitor

final class LiveChartSamplingTests: XCTestCase {
    func testDownsamplePreservesSmallSeries() {
        let input = [1.0, 2.0, 3.0, 4.0]
        XCTAssertEqual(ChartSampler.downsample(input, maxPoints: 72), input)
    }

    func testDownsampleRespectsMaxPointsAndEndpoints() {
        let input = (0..<900).map { Double($0) }
        let sampled = ChartSampler.downsample(input, maxPoints: 72)
        XCTAssertEqual(sampled.count, 72)
        XCTAssertEqual(sampled.first, 0.0)
        XCTAssertEqual(sampled.last, 899.0)
    }

    func testNiceMaxValueAppliesPaddingAndMinimumFloor() {
        XCTAssertEqual(ChartSampler.niceMaxValue(for: [], minimum: 1024), 1024)
        XCTAssertEqual(ChartSampler.niceMaxValue(for: [100, 200], minimum: 1024), 1024)
        XCTAssertEqual(ChartSampler.niceMaxValue(for: [10_000], minimum: 1024), 11_500, accuracy: 0.01)
    }
}

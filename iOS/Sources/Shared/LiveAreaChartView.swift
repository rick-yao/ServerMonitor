import ServerMonitorCore
import UIKit

/// Pure value-type sampling helper used by `LiveAreaChartView` (and unit tested).
public enum ChartSampler {
    /// Downsamples an arbitrary series into at most `maxPoints` values while preserving endpoints.
    public static func downsample(_ values: [Double], maxPoints: Int = 72) -> [Double] {
        var out: [Double] = []
        downsample(values, maxPoints: maxPoints, into: &out)
        return out
    }

    /// Zero-allocation in-place downsampler writing into a reusable scratch buffer.
    public static func downsample(_ values: [Double], maxPoints: Int = 72, into out: inout [Double]) {
        out.removeAll(keepingCapacity: true)
        guard !values.isEmpty else { return }
        guard maxPoints >= 2, values.count > maxPoints else {
            out.append(contentsOf: values)
            return
        }
        let bucketCount = maxPoints - 2
        let interiorCount = values.count - 2
        out.append(values[0])

        for bucket in 0..<bucketCount {
            let start = 1 + (bucket * interiorCount) / bucketCount
            let end = max(start + 1, 1 + ((bucket + 1) * interiorCount) / bucketCount)
            var sum = 0.0
            var count = 0
            let upper = min(end, values.count - 1)
            if start < upper {
                for idx in start..<upper {
                    sum += values[idx]
                    count &+= 1
                }
            }
            if count > 0 {
                out.append(sum / Double(count))
            }
        }

        out.append(values[values.count - 1])
    }

    /// Zero-allocation direct downsampler from `TimeSeriesPoint` into a reusable scratch buffer.
    public static func downsamplePoints(
        _ points: [TimeSeriesPoint],
        keyPath: KeyPath<TimeSeriesPoint, Double>,
        maxPoints: Int = 72,
        into out: inout [Double]
    ) {
        out.removeAll(keepingCapacity: true)
        let n = points.count
        guard n > 0 else { return }
        guard maxPoints >= 2, n > maxPoints else {
            for p in points {
                out.append(p[keyPath: keyPath])
            }
            return
        }

        let bucketCount = maxPoints - 2
        let interiorCount = n - 2
        out.append(points[0][keyPath: keyPath])

        for bucket in 0..<bucketCount {
            let start = 1 + (bucket * interiorCount) / bucketCount
            let end = max(start + 1, 1 + ((bucket + 1) * interiorCount) / bucketCount)
            var sum = 0.0
            var count = 0
            let upper = min(end, n - 1)
            if start < upper {
                for idx in start..<upper {
                    sum += points[idx][keyPath: keyPath]
                    count &+= 1
                }
            }
            if count > 0 {
                out.append(sum / Double(count))
            }
        }

        out.append(points[n - 1][keyPath: keyPath])
    }

    /// Computes a clean upper Y-axis bound for auto-scaled metrics (e.g., network speed).
    public static func niceMaxValue(for values: [Double], minimum: Double = 1024) -> Double {
        let rawMax = values.max() ?? 0
        guard rawMax > 0 else { return minimum }
        return max(minimum, rawMax * 1.15)
    }

    /// Computes the max across two `TimeSeriesPoint` key paths with zero intermediate array allocation.
    public static func niceMaxValue(
        in points: [TimeSeriesPoint],
        keyPath1: KeyPath<TimeSeriesPoint, Double>,
        keyPath2: KeyPath<TimeSeriesPoint, Double>,
        minimum: Double = 1024
    ) -> Double {
        var rawMax = 0.0
        for p in points {
            let v1 = p[keyPath: keyPath1]
            let v2 = p[keyPath: keyPath2]
            if v1 > rawMax { rawMax = v1 }
            if v2 > rawMax { rawMax = v2 }
        }
        guard rawMax > 0 else { return minimum }
        return max(minimum, rawMax * 1.15)
    }
}

/// Extreme-performance pure CoreAnimation live area-line chart with:
/// - ZERO `CAGradientLayer.mask` (eliminates all GPU offscreen render passes & @3x offscreen textures!)
/// - ZERO internal Auto Layout constraints (pure manual frame layout)
/// - ZERO intermediate array allocations (reused 72-element scratch buffers)
/// - ZERO `CGPath(ellipseIn:)` allocations (fixed 6x6 `CALayer` translated via `position`)
/// - Dirty-gated redraws (skips identical timestamps/bounds completely)
final class LiveAreaChartView: UIView {
    private struct SeriesLayers {
        let fillLayer = CAShapeLayer()
        let strokeLayer = CAShapeLayer()
        let dotLayer = CALayer()
        var lastColor: UIColor?
        var lastAlpha: CGFloat = -1
    }

    private struct StoredSeries {
        var samples: [Double] = []
        var strokeColor: UIColor = Theme.cpu
        var fillAlpha: CGFloat = 0.14
    }

    private let gridLayer = CAShapeLayer()
    private var seriesLayers: [SeriesLayers] = []
    private var storedSeries: [StoredSeries] = []
    private let topAxisLabel = UILabel()
    private let midAxisLabel = UILabel()
    private let emptyLabel = UILabel()

    private var currentMaxY: Double = 100
    private var lastGridSize: CGSize = .zero
    private var lastLayoutSize: CGSize = .zero
    private var activeSeriesCount: Int = 0
    private var lastRenderedTimestamp: Date?
    private var lastRenderedCount: Int = -1
    private var lastRenderedMaxY: Double = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = hairlineWidth
        gridLayer.lineDashPattern = [3, 3]
        layer.addSublayer(gridLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.lastGridSize = .zero
            for i in 0..<self.seriesLayers.count {
                self.seriesLayers[i].lastColor = nil
            }
            self.redrawLayers()
        }

        let axisFont = Theme.monoFont(size: 10, weight: .medium)
        topAxisLabel.font = axisFont
        topAxisLabel.textColor = .tertiaryLabel
        topAxisLabel.textAlignment = .right

        midAxisLabel.font = axisFont
        midAxisLabel.textColor = .tertiaryLabel
        midAxisLabel.textAlignment = .right

        emptyLabel.text = "等待采样数据…"
        emptyLabel.font = .systemFont(ofSize: 12, weight: .regular)
        emptyLabel.textColor = .tertiaryLabel
        emptyLabel.textAlignment = .center

        addSubview(topAxisLabel)
        addSubview(midAxisLabel)
        addSubview(emptyLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Zero-copy update for a single metric series directly from `[TimeSeriesPoint]`.
    func updateSingle(
        points: [TimeSeriesPoint],
        keyPath: KeyPath<TimeSeriesPoint, Double>,
        color: UIColor,
        fillAlpha: CGFloat = 0.14,
        maxY: Double,
        maxLabel: String,
        midLabel: String
    ) {
        let latestTs = points.last?.timestamp
        if activeSeriesCount == 1,
           latestTs == lastRenderedTimestamp,
           points.count == lastRenderedCount,
           abs(maxY - lastRenderedMaxY) < 0.001,
           storedSeries.first?.strokeColor === color {
            return
        }
        lastRenderedTimestamp = latestTs
        lastRenderedCount = points.count
        lastRenderedMaxY = maxY

        ensureStorageCount(1)
        ChartSampler.downsamplePoints(points, keyPath: keyPath, maxPoints: 72, into: &storedSeries[0].samples)
        storedSeries[0].strokeColor = color
        storedSeries[0].fillAlpha = fillAlpha
        activeSeriesCount = 1
        finishUpdate(maxY: maxY, maxLabel: maxLabel, midLabel: midLabel)
    }

    /// Zero-copy update for dual metric series (e.g., Network Rx & Tx) directly from `[TimeSeriesPoint]`.
    func updateDual(
        points: [TimeSeriesPoint],
        keyPath1: KeyPath<TimeSeriesPoint, Double>,
        color1: UIColor,
        fillAlpha1: CGFloat = 0.13,
        keyPath2: KeyPath<TimeSeriesPoint, Double>,
        color2: UIColor,
        fillAlpha2: CGFloat = 0.09,
        maxY: Double,
        maxLabel: String,
        midLabel: String
    ) {
        let latestTs = points.last?.timestamp
        if activeSeriesCount == 2,
           latestTs == lastRenderedTimestamp,
           points.count == lastRenderedCount,
           abs(maxY - lastRenderedMaxY) < 0.001,
           topAxisLabel.text == maxLabel {
            return
        }
        lastRenderedTimestamp = latestTs
        lastRenderedCount = points.count
        lastRenderedMaxY = maxY

        ensureStorageCount(2)
        ChartSampler.downsamplePoints(points, keyPath: keyPath1, maxPoints: 72, into: &storedSeries[0].samples)
        storedSeries[0].strokeColor = color1
        storedSeries[0].fillAlpha = fillAlpha1

        ChartSampler.downsamplePoints(points, keyPath: keyPath2, maxPoints: 72, into: &storedSeries[1].samples)
        storedSeries[1].strokeColor = color2
        storedSeries[1].fillAlpha = fillAlpha2

        activeSeriesCount = 2
        finishUpdate(maxY: maxY, maxLabel: maxLabel, midLabel: midLabel)
    }

    func clear(maxY: Double = 100, maxLabel: String = "100%", midLabel: String = "50%") {
        guard activeSeriesCount != 0 || lastRenderedCount != 0 else { return }
        lastRenderedTimestamp = nil
        lastRenderedCount = 0
        lastRenderedMaxY = maxY
        activeSeriesCount = 0
        finishUpdate(maxY: maxY, maxLabel: maxLabel, midLabel: midLabel)
    }

    private func finishUpdate(maxY: Double, maxLabel: String, midLabel: String) {
        currentMaxY = max(maxY, 0.001)

        if topAxisLabel.text != maxLabel { topAxisLabel.text = maxLabel }
        if midAxisLabel.text != midLabel { midAxisLabel.text = midLabel }

        var hasData = false
        for i in 0..<activeSeriesCount where storedSeries[i].samples.count >= 2 {
            hasData = true
            break
        }

        if emptyLabel.isHidden != hasData { emptyLabel.isHidden = hasData }
        if topAxisLabel.isHidden != !hasData { topAxisLabel.isHidden = !hasData }
        if midAxisLabel.isHidden != !hasData { midAxisLabel.isHidden = !hasData }

        ensureLayerCount(activeSeriesCount)
        redrawLayers()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 8, size.height > 8 else { return }
        if lastLayoutSize != size {
            lastLayoutSize = size
            let axisW: CGFloat = min(92, size.width - 4)
            topAxisLabel.frame = CGRect(x: size.width - axisW - 2, y: 2, width: axisW, height: 13)
            midAxisLabel.frame = CGRect(x: size.width - axisW - 2, y: size.height * 0.5 - 10, width: axisW, height: 13)
            emptyLabel.frame = bounds
            redrawLayers()
        }
    }

    private func ensureStorageCount(_ count: Int) {
        while storedSeries.count < count {
            var item = StoredSeries()
            item.samples.reserveCapacity(72)
            storedSeries.append(item)
        }
    }

    private func ensureLayerCount(_ count: Int) {
        while seriesLayers.count < count {
            let group = SeriesLayers()
            group.fillLayer.strokeColor = nil

            group.strokeLayer.fillColor = UIColor.clear.cgColor
            group.strokeLayer.lineWidth = 1.8
            group.strokeLayer.lineCap = .round
            group.strokeLayer.lineJoin = .round

            group.dotLayer.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
            group.dotLayer.cornerRadius = 3

            layer.insertSublayer(group.fillLayer, above: gridLayer)
            layer.insertSublayer(group.strokeLayer, above: group.fillLayer)
            layer.insertSublayer(group.dotLayer, above: group.strokeLayer)
            seriesLayers.append(group)
        }
        for i in 0..<seriesLayers.count {
            let hidden = i >= count
            if seriesLayers[i].strokeLayer.isHidden != hidden {
                seriesLayers[i].fillLayer.isHidden = hidden
                seriesLayers[i].strokeLayer.isHidden = hidden
                seriesLayers[i].dotLayer.isHidden = hidden
            }
        }
    }

    private func redrawLayers() {
        let width = bounds.width
        let height = bounds.height
        guard width > 8, height > 8 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let topInset: CGFloat = 6
        let bottomInset: CGFloat = 6
        let plotHeight = max(1, height - topInset - bottomInset)
        let baselineY = topInset + plotHeight

        if lastGridSize != bounds.size {
            lastGridSize = bounds.size
            gridLayer.frame = bounds
            gridLayer.strokeColor = UIColor.separator.withAlphaComponent(0.42).cgColor
            let gridPath = CGMutablePath()
            for fraction in [CGFloat(0.0), 0.5, 1.0] {
                let y = topInset + plotHeight * fraction
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: width, y: y))
            }
            gridLayer.path = gridPath
        }

        let invMaxY = 1.0 / currentMaxY

        for index in 0..<activeSeriesCount {
            let item = storedSeries[index]
            var layers = seriesLayers[index]

            if layers.fillLayer.frame != bounds {
                layers.fillLayer.frame = bounds
                layers.strokeLayer.frame = bounds
            }

            let sampled = item.samples
            let n = sampled.count
            guard n >= 2 else {
                layers.strokeLayer.path = nil
                layers.fillLayer.path = nil
                layers.dotLayer.isHidden = true
                continue
            }

            let stepX = width / CGFloat(n - 1)
            let linePath = CGMutablePath()
            let areaPath = CGMutablePath()
            var lastPoint = CGPoint.zero

            for i in 0..<n {
                let normalized = min(1.0, max(0.0, sampled[i] * invMaxY))
                let x = CGFloat(i) * stepX
                let y = topInset + plotHeight * CGFloat(1.0 - normalized)
                let pt = CGPoint(x: x, y: y)
                if i == 0 {
                    linePath.move(to: pt)
                    areaPath.move(to: CGPoint(x: x, y: baselineY))
                    areaPath.addLine(to: pt)
                } else {
                    linePath.addLine(to: pt)
                    areaPath.addLine(to: pt)
                }
                lastPoint = pt
            }

            areaPath.addLine(to: CGPoint(x: lastPoint.x, y: baselineY))
            areaPath.closeSubpath()

            if layers.lastColor !== item.strokeColor || layers.lastAlpha != item.fillAlpha {
                layers.lastColor = item.strokeColor
                layers.lastAlpha = item.fillAlpha
                let cgStroke = item.strokeColor.cgColor
                layers.strokeLayer.strokeColor = cgStroke
                layers.dotLayer.backgroundColor = cgStroke
                layers.fillLayer.fillColor = item.strokeColor.withAlphaComponent(item.fillAlpha).cgColor
                seriesLayers[index] = layers
            }

            layers.strokeLayer.path = linePath
            layers.fillLayer.path = areaPath
            layers.dotLayer.isHidden = false
            layers.dotLayer.position = lastPoint
        }
    }
}

import SwiftUI

/// Descriptor for a single time-series line (with optional gradient area fill) in `LightweightTimeSeriesChart`.
struct LightweightChartSeries {
    let color: Color
    let lineWidth: CGFloat
    let dash: [CGFloat]
    let fillTopOpacity: Double?
    let value: (TimeSeriesPoint) -> Double

    init(
        color: Color,
        lineWidth: CGFloat = 1.75,
        dash: [CGFloat] = [],
        fillTopOpacity: Double? = nil,
        value: @escaping (TimeSeriesPoint) -> Double
    ) {
        self.color = color
        self.lineWidth = lineWidth
        self.dash = dash
        self.fillTopOpacity = fillTopOpacity
        self.value = value
    }
}

/// Zero-dependency native SwiftUI `Canvas` time-series chart replacing `Swift Charts`.
///
/// Architecture for 60fps+ live window resizing:
/// - **Zero `GeometryReader`** in the resting / resize path: axis labels use plain SwiftUI
///   `VStack`/`HStack` + `Spacer()` around a pure-vector `Canvas(rendersAsynchronously: true)`.
/// - **Zero `context.resolve(Text)` inside `Canvas`**: avoids expensive per-pixel CoreText
///   re-resolution during live resize.
/// - **Isolated hover overlay**: only mounts geometry/crosshair when the pointer is actively inside.
struct LightweightTimeSeriesChart<HoverContent: View>: View {
    let history: [TimeSeriesPoint]
    let xDomain: ClosedRange<Date>
    let fixedYMax: Double?
    let timeRange: ChartTimeRange
    let yLabelWidth: CGFloat
    let yLabel: (Double) -> String
    let series: [LightweightChartSeries]
    let hoverContent: (TimeSeriesPoint) -> HoverContent

    private let topPad: CGFloat = 5
    private let bottomAxisHeight: CGFloat = 14
    private let trailingPad: CGFloat = 4

    init(
        history: [TimeSeriesPoint],
        xDomain: ClosedRange<Date>,
        fixedYMax: Double? = nil,
        timeRange: ChartTimeRange,
        yLabelWidth: CGFloat = 34,
        yLabel: @escaping (Double) -> String,
        series: [LightweightChartSeries],
        @ViewBuilder hoverContent: @escaping (TimeSeriesPoint) -> HoverContent
    ) {
        self.history = history
        self.xDomain = xDomain
        self.fixedYMax = fixedYMax
        self.timeRange = timeRange
        self.yLabelWidth = yLabelWidth
        self.yLabel = yLabel
        self.series = series
        self.hoverContent = hoverContent
    }

    private var resolvedYMax: Double {
        if let fixedYMax, fixedYMax > 0 {
            return fixedYMax
        }
        var maxVal: Double = 0
        for item in series {
            for point in history {
                let v = item.value(point)
                if v.isFinite && v > maxVal {
                    maxVal = v
                }
            }
        }
        return Self.niceCeiling(for: maxVal)
    }

    private var yTicks: [Double] {
        let top = resolvedYMax
        return [0, top * 0.5, top]
    }

    private var xTicks: [Date] {
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        return [0.0, 1.0 / 3.0, 2.0 / 3.0, 1.0].map { frac in
            Date(timeIntervalSince1970: start + span * frac)
        }
    }

    var body: some View {
        let yMax = resolvedYMax
        let ticksY = yTicks
        let ticksX = xTicks

        HStack(alignment: .top, spacing: 4) {
            // Y-axis labels (top -> mid -> bottom, plain SwiftUI Text — zero GeometryReader, zero Canvas text resolve)
            VStack(alignment: .trailing, spacing: 0) {
                Text(yLabel(ticksY[2]))
                Spacer(minLength: 0)
                Text(yLabel(ticksY[1]))
                Spacer(minLength: 0)
                Text(yLabel(ticksY[0]))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .frame(width: yLabelWidth, alignment: .trailing)
            .padding(.bottom, bottomAxisHeight)

            // Plot canvas + X-axis labels
            VStack(spacing: 1) {
                LightweightChartPlotCanvas(
                    history: history,
                    xDomain: xDomain,
                    yMax: yMax,
                    ticksY: ticksY,
                    ticksX: ticksX,
                    topPad: topPad,
                    trailingPad: trailingPad,
                    series: series
                )
                .overlay {
                    LightweightChartHoverOverlay(
                        history: history,
                        xDomain: xDomain,
                        yMax: yMax,
                        topPad: topPad,
                        trailingPad: trailingPad,
                        primarySeries: series.first,
                        hoverContent: hoverContent
                    )
                }

                HStack(spacing: 0) {
                    ForEach(Array(ticksX.enumerated()), id: \.offset) { index, tick in
                        Text(DetailDashboardHelpers.formatChartTime(tick, range: timeRange))
                            .frame(
                                maxWidth: .infinity,
                                alignment: index == 0 ? .leading : (index == ticksX.count - 1 ? .trailing : .center)
                            )
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(height: bottomAxisHeight)
                .padding(.trailing, trailingPad)
            }
        }
    }

    // MARK: - Curve & Scale Math

    /// Evenly subsamples a dense history window to at most `maxPoints` while preserving endpoints.
    static func decimate(_ points: [TimeSeriesPoint], maxPoints: Int) -> [TimeSeriesPoint] {
        guard points.count > maxPoints, maxPoints >= 2 else { return points }
        var result: [TimeSeriesPoint] = []
        result.reserveCapacity(maxPoints)
        let lastIndex = points.count - 1
        let step = Double(lastIndex) / Double(maxPoints - 1)
        for i in 0..<(maxPoints - 1) {
            result.append(points[Int((Double(i) * step).rounded())])
        }
        result.append(points[lastIndex])
        return result
    }

    /// Fritsch-Carlson monotone cubic interpolation — smooth without overshooting `[minY, maxY]`.
    static func makeMonotonePath(points: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 1 else { return path }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        let n = points.count
        var slopes = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = points[i + 1].x - points[i].x
            slopes[i] = abs(dx) > 0.0001 ? ((points[i + 1].y - points[i].y) / dx) : 0
        }

        var tangents = [CGFloat](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            if slopes[i - 1] * slopes[i] <= 0 {
                tangents[i] = 0
            } else {
                tangents[i] = (slopes[i - 1] + slopes[i]) * 0.5
            }
        }

        for i in 0..<(n - 1) {
            let p0 = points[i]
            let p1 = points[i + 1]
            let dx = p1.x - p0.x
            if abs(dx) <= 0.0001 {
                path.addLine(to: p1)
                continue
            }
            let third = dx / 3.0
            let c1y = min(maxY, max(minY, p0.y + tangents[i] * third))
            let c2y = min(maxY, max(minY, p1.y - tangents[i + 1] * third))
            path.addCurve(
                to: p1,
                control1: CGPoint(x: p0.x + third, y: c1y),
                control2: CGPoint(x: p1.x - third, y: c2y)
            )
        }
        return path
    }

    static func niceCeiling(for rawMax: Double) -> Double {
        guard rawMax.isFinite && rawMax > 0 else { return 1024 }
        let padded = rawMax * 1.15
        let magnitude = pow(10.0, floor(log10(padded)))
        let normalized = padded / magnitude
        let step: Double
        if normalized <= 1.2 {
            step = 1.2
        } else if normalized <= 2.0 {
            step = 2.0
        } else if normalized <= 5.0 {
            step = 5.0
        } else {
            step = 10.0
        }
        return step * magnitude
    }
}

/// Pure-vector asynchronous `Canvas` (ZERO `Text` resolution, ZERO `GeometryReader`).
private struct LightweightChartPlotCanvas: View {
    @Environment(\.isWindowLiveResizing) private var isLiveResizing

    let history: [TimeSeriesPoint]
    let xDomain: ClosedRange<Date>
    let yMax: Double
    let ticksY: [Double]
    let ticksX: [Date]
    let topPad: CGFloat
    let trailingPad: CGFloat
    let series: [LightweightChartSeries]

    var body: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let plotWidth = max(1, size.width - trailingPad)
            let plotHeight = max(1, size.height - topPad - 2)
            guard plotWidth > 4, plotHeight > 4 else { return }
            let plotRect = CGRect(x: 0, y: topPad, width: plotWidth, height: plotHeight)

            let startEpoch = xDomain.lowerBound.timeIntervalSince1970
            let span = max(1.0, xDomain.upperBound.timeIntervalSince1970 - startEpoch)

            func xPos(_ date: Date) -> CGFloat {
                let ratio = min(1.0, max(0.0, (date.timeIntervalSince1970 - startEpoch) / span))
                return plotRect.minX + CGFloat(ratio) * plotRect.width
            }

            func yPos(_ value: Double) -> CGFloat {
                guard yMax > 0, value.isFinite else { return plotRect.maxY }
                let ratio = min(1.0, max(0.0, value / yMax))
                return plotRect.maxY - CGFloat(ratio) * plotRect.height
            }

            // 1. Horizontal dashed gridlines
            for tick in ticksY {
                let y = yPos(tick)
                var line = Path()
                line.move(to: CGPoint(x: plotRect.minX, y: y))
                line.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                context.stroke(
                    line,
                    with: .color(Color.secondary.opacity(0.22)),
                    style: StrokeStyle(lineWidth: 0.5, dash: [2, 3])
                )
            }

            // 2. Vertical subtle gridlines
            for tick in ticksX {
                let x = xPos(tick)
                var line = Path()
                line.move(to: CGPoint(x: x, y: plotRect.minY))
                line.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                context.stroke(
                    line,
                    with: .color(Color.secondary.opacity(0.12)),
                    style: StrokeStyle(lineWidth: 0.5)
                )
            }

            guard history.count >= 2 else { return }

            let sampledHistory = LightweightTimeSeriesChart<EmptyView>.decimate(history, maxPoints: isLiveResizing ? 40 : 64)
            var clippedContext = context
            clippedContext.clip(to: Path(plotRect.insetBy(dx: 0, dy: -2)))

            for item in series {
                let cgPoints = sampledHistory.map { pt in
                    CGPoint(x: xPos(pt.timestamp), y: yPos(item.value(pt)))
                }
                let linePath: Path
                if isLiveResizing {
                    var fastPath = Path()
                    if let first = cgPoints.first {
                        fastPath.move(to: first)
                        for pt in cgPoints.dropFirst() {
                            fastPath.addLine(to: pt)
                        }
                    }
                    linePath = fastPath
                } else {
                    linePath = LightweightTimeSeriesChart<EmptyView>.makeMonotonePath(
                        points: cgPoints,
                        minY: plotRect.minY,
                        maxY: plotRect.maxY
                    )
                }

                if !isLiveResizing,
                   let topOpacity = item.fillTopOpacity,
                   let first = cgPoints.first,
                   let last = cgPoints.last {
                    var areaPath = linePath
                    areaPath.addLine(to: CGPoint(x: last.x, y: plotRect.maxY))
                    areaPath.addLine(to: CGPoint(x: first.x, y: plotRect.maxY))
                    areaPath.closeSubpath()

                    let gradient = Gradient(colors: [
                        item.color.opacity(topOpacity),
                        item.color.opacity(0.02)
                    ])
                    clippedContext.fill(
                        areaPath,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                            endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                        )
                    )
                }

                clippedContext.stroke(
                    linePath,
                    with: .color(item.color),
                    style: StrokeStyle(
                        lineWidth: item.lineWidth,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: item.dash
                    )
                )
            }
        }
        .allowsHitTesting(false)
    }
}

/// Zero-overhead hover crosshair & tooltip overlay. Renders `Color.clear` when not hovered
/// so window resizing never invokes any hover layout or `GeometryReader` work.
private struct LightweightChartHoverOverlay<HoverContent: View>: View {
    let history: [TimeSeriesPoint]
    let xDomain: ClosedRange<Date>
    let yMax: Double
    let topPad: CGFloat
    let trailingPad: CGFloat
    let primarySeries: LightweightChartSeries?
    let hoverContent: (TimeSeriesPoint) -> HoverContent

    @State private var hoverLocationX: CGFloat?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocationX = location.x
                    case .ended:
                        hoverLocationX = nil
                    }
                }

            if let hoverX = hoverLocationX, !history.isEmpty {
                GeometryReader { geo in
                    let plotWidth = max(1, geo.size.width - trailingPad)
                    let plotHeight = max(1, geo.size.height - topPad - 2)
                    let plotRect = CGRect(x: 0, y: topPad, width: plotWidth, height: plotHeight)

                    if hoverX >= plotRect.minX && hoverX <= plotRect.maxX,
                       let hPoint = nearestPoint(forHoverX: hoverX, in: plotRect) {
                        let hx = xPosition(for: hPoint.timestamp, in: plotRect)

                        ZStack(alignment: .topLeading) {
                            Canvas { context, _ in
                                var rule = Path()
                                rule.move(to: CGPoint(x: hx, y: plotRect.minY))
                                rule.addLine(to: CGPoint(x: hx, y: plotRect.maxY))
                                context.stroke(
                                    rule,
                                    with: .color(Color.secondary.opacity(0.45)),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                                )

                                if let primary = primarySeries {
                                    let hy = yPosition(for: primary.value(hPoint), in: plotRect)
                                    let dotRect = CGRect(x: hx - 3, y: hy - 3, width: 6, height: 6)
                                    context.fill(Path(ellipseIn: dotRect), with: .color(primary.color))
                                }
                            }
                            .allowsHitTesting(false)

                            hoverContent(hPoint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                                )
                                .fixedSize()
                                .position(
                                    x: min(max(74, hx), max(74, plotRect.width - 74)),
                                    y: max(12, topPad + 8)
                                )
                                .allowsHitTesting(false)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func xPosition(for date: Date, in rect: CGRect) -> CGFloat {
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        let ratio = min(1.0, max(0.0, (date.timeIntervalSince1970 - start) / span))
        return rect.minX + CGFloat(ratio) * rect.width
    }

    private func yPosition(for value: Double, in rect: CGRect) -> CGFloat {
        guard yMax > 0, value.isFinite else { return rect.maxY }
        let clamped = min(1.0, max(0.0, value / yMax))
        return rect.maxY - CGFloat(clamped) * rect.height
    }

    private func nearestPoint(forHoverX hoverX: CGFloat, in rect: CGRect) -> TimeSeriesPoint? {
        guard rect.width > 0 else { return nil }
        let ratio = min(1.0, max(0.0, Double((hoverX - rect.minX) / rect.width)))
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        let targetDate = Date(timeIntervalSince1970: start + span * ratio)
        return DetailDashboardHelpers.nearestPoint(in: history, to: targetDate)
    }
}

/// Ultra-lightweight `Canvas` sparkline for overview wall cards (zero `Charts.framework` dependency).
struct LightweightSparklineView: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            guard values.count >= 2, size.width > 1, size.height > 1 else { return }
            let padTop: CGFloat = 2
            let padBottom: CGFloat = 1
            let drawHeight = max(1, size.height - padTop - padBottom)
            let denom = max(1, values.count - 1)
            let safeMax = max(1, maxValue)

            let points: [CGPoint] = values.enumerated().map { idx, val in
                let x = (CGFloat(idx) / CGFloat(denom)) * size.width
                let ratio = min(1.0, max(0.0, val / safeMax))
                let y = padTop + (1.0 - CGFloat(ratio)) * drawHeight
                return CGPoint(x: x, y: y)
            }

            let linePath = LightweightTimeSeriesChart<EmptyView>.makeMonotonePath(
                points: points,
                minY: padTop,
                maxY: size.height - padBottom
            )

            if let first = points.first, let last = points.last {
                var areaPath = linePath
                areaPath.addLine(to: CGPoint(x: last.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: first.x, y: size.height))
                areaPath.closeSubpath()

                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                        startPoint: CGPoint(x: size.width * 0.5, y: padTop),
                        endPoint: CGPoint(x: size.width * 0.5, y: size.height)
                    )
                )
            }

            context.stroke(
                linePath,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )
        }
        .allowsHitTesting(false)
    }
}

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
/// Eliminates `Charts.framework` linkage, generic metadata overhead, and per-sample mark nodes.
struct LightweightTimeSeriesChart<HoverContent: View>: View {
    let history: [TimeSeriesPoint]
    let xDomain: ClosedRange<Date>
    let fixedYMax: Double?
    let timeRange: ChartTimeRange
    let yLabelWidth: CGFloat
    let yLabel: (Double) -> String
    let series: [LightweightChartSeries]
    let hoverContent: (TimeSeriesPoint) -> HoverContent

    @State private var hoverLocationX: CGFloat?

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
        let topPad: CGFloat = 6
        let bottomAxisHeight: CGFloat = 15
        let trailingPad: CGFloat = 6

        GeometryReader { geo in
            let plotLeft = yLabelWidth + 4
            let plotWidth = max(1, geo.size.width - plotLeft - trailingPad)
            let plotHeight = max(1, geo.size.height - topPad - bottomAxisHeight)
            let plotRect = CGRect(x: plotLeft, y: topPad, width: plotWidth, height: plotHeight)

            let hoveredPoint = nearestPoint(forHoverX: hoverLocationX, in: plotRect)
            let hoveredX = hoveredPoint.map { xPosition(for: $0.timestamp, in: plotRect) }

            ZStack(alignment: .topLeading) {
                // Static data-driven curve layer (independent of hoverLocationX so cursor movement never rebuilds splines!)
                LightweightChartPlotCanvas(
                    history: history,
                    xDomain: xDomain,
                    yMax: yMax,
                    ticksY: ticksY,
                    ticksX: ticksX,
                    plotRect: plotRect,
                    series: series
                )
                .allowsHitTesting(false)

                // Lightweight hover crosshair & dot overlay (only draws 1 line + 1 circle on cursor move)
                if let hx = hoveredX, let hPoint = hoveredPoint {
                    Canvas { context, _ in
                        var rule = Path()
                        rule.move(to: CGPoint(x: hx, y: plotRect.minY))
                        rule.addLine(to: CGPoint(x: hx, y: plotRect.maxY))
                        context.stroke(
                            rule,
                            with: .color(Color.secondary.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                        )

                        if let primary = series.first {
                            let hy = yPosition(for: primary.value(hPoint), yMax: yMax, in: plotRect)
                            let dotRect = CGRect(x: hx - 3, y: hy - 3, width: 6, height: 6)
                            context.fill(Path(ellipseIn: dotRect), with: .color(primary.color))
                        }
                    }
                    .allowsHitTesting(false)
                }

                // Y-axis labels (leading)
                ForEach(Array(ticksY.enumerated()), id: \.offset) { _, tick in
                    let y = yPosition(for: tick, yMax: yMax, in: plotRect)
                    Text(yLabel(tick))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: yLabelWidth, alignment: .trailing)
                        .position(x: yLabelWidth * 0.5, y: y)
                        .allowsHitTesting(false)
                }

                // X-axis time labels (bottom)
                HStack(spacing: 0) {
                    ForEach(Array(ticksX.enumerated()), id: \.offset) { index, tick in
                        Text(DetailDashboardHelpers.formatChartTime(tick, range: timeRange))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(
                                maxWidth: .infinity,
                                alignment: index == 0 ? .leading : (index == ticksX.count - 1 ? .trailing : .center)
                            )
                    }
                }
                .frame(width: plotWidth, height: bottomAxisHeight)
                .offset(x: plotLeft, y: plotRect.maxY + 1)
                .allowsHitTesting(false)

                // Unified hover tooltip card clamped cleanly inside chart bounds
                if let hPoint = hoveredPoint, let hx = hoveredX {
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
                            x: min(max(plotLeft + 74, hx), geo.size.width - 74),
                            y: max(12, topPad + 8)
                        )
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    if location.x >= plotRect.minX && location.x <= plotRect.maxX {
                        hoverLocationX = location.x
                    } else {
                        hoverLocationX = nil
                    }
                case .ended:
                    hoverLocationX = nil
                }
            }
        }
    }

    // MARK: - Coordinate & Curve Math

    private func xPosition(for date: Date, in rect: CGRect) -> CGFloat {
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        let ratio = (date.timeIntervalSince1970 - start) / span
        let clamped = min(1.0, max(0.0, ratio))
        return rect.minX + CGFloat(clamped) * rect.width
    }

    private func yPosition(for value: Double, yMax: Double, in rect: CGRect) -> CGFloat {
        guard yMax > 0, value.isFinite else { return rect.maxY }
        let clamped = min(1.0, max(0.0, value / yMax))
        return rect.maxY - CGFloat(clamped) * rect.height
    }

    private func nearestPoint(forHoverX hoverX: CGFloat?, in rect: CGRect) -> TimeSeriesPoint? {
        guard let hoverX, !history.isEmpty, rect.width > 0 else { return nil }
        let ratio = Double((hoverX - rect.minX) / rect.width)
        let clamped = min(1.0, max(0.0, ratio))
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        let targetDate = Date(timeIntervalSince1970: start + span * clamped)
        return DetailDashboardHelpers.nearestPoint(in: history, to: targetDate)
    }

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

/// Separate data-driven curve `Canvas` isolated from hover state so moving the pointer
/// across a chart only updates the lightweight crosshair overlay without rebuilding splines.
private struct LightweightChartPlotCanvas: View {
    let history: [TimeSeriesPoint]
    let xDomain: ClosedRange<Date>
    let yMax: Double
    let ticksY: [Double]
    let ticksX: [Date]
    let plotRect: CGRect
    let series: [LightweightChartSeries]

    var body: some View {
        Canvas { context, _ in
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

            let sampledHistory = LightweightTimeSeriesChart<EmptyView>.decimate(history, maxPoints: 120)
            var clippedContext = context
            clippedContext.clip(to: Path(plotRect.insetBy(dx: 0, dy: -2)))

            for item in series {
                let cgPoints = sampledHistory.map { pt in
                    CGPoint(x: xPos(pt.timestamp), y: yPos(item.value(pt)))
                }
                let linePath = LightweightTimeSeriesChart<EmptyView>.makeMonotonePath(
                    points: cgPoints,
                    minY: plotRect.minY,
                    maxY: plotRect.maxY
                )

                if let topOpacity = item.fillTopOpacity,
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
    }

    private func xPos(_ date: Date) -> CGFloat {
        let start = xDomain.lowerBound.timeIntervalSince1970
        let span = max(1, xDomain.upperBound.timeIntervalSince1970 - start)
        let ratio = (date.timeIntervalSince1970 - start) / span
        let clamped = min(1.0, max(0.0, ratio))
        return plotRect.minX + CGFloat(clamped) * plotRect.width
    }

    private func yPos(_ value: Double) -> CGFloat {
        guard yMax > 0, value.isFinite else { return plotRect.maxY }
        let clamped = min(1.0, max(0.0, value / yMax))
        return plotRect.maxY - CGFloat(clamped) * plotRect.height
    }
}

/// Ultra-lightweight `Canvas` sparkline for overview wall cards (zero `Charts.framework` dependency).
struct LightweightSparklineView: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        Canvas { context, size in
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

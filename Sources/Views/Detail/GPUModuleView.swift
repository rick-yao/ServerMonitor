import SwiftUI

/// Real-time GPU utilization module supporting integrated GPUs (核显, e.g. Intel UHD/Iris/Arc & AMD APU)
/// and discrete GPUs (独显, e.g. NVIDIA / AMD / Intel Arc), including multi-GPU and SR-IOV hosts.
struct GPUModuleView: View {
    let summary: GPUSummary
    let history: [TimeSeriesPoint]
    let timeRange: ChartTimeRange
    let referenceDate: Date

    @State private var isSideBySide: Bool = true

    private var xDomain: ClosedRange<Date> {
        DetailDashboardHelpers.chartXDomain(referenceDate: referenceDate, range: timeRange)
    }

    private var gpuHistoryPoints: [TimeSeriesPoint] {
        history.filter { $0.gpuUtilPercent != nil }
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                DetailSectionHeader(title: headerTitle, systemImage: "display") {
                    HStack(spacing: 6) {
                        if summary.devices.count > 1 {
                            Text("\(summary.devices.count) 张设备")
                                .font(AppTypography.microBadge)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                        }
                        if let maxUtil = summary.maxUtilizationPercent {
                            Text("峰值 \(formatPercent(maxUtil))")
                                .font(AppTypography.pillValue)
                                .foregroundStyle(usageColor(maxUtil))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(usageColor(maxUtil).opacity(0.12), in: Capsule())
                        }
                    }
                }

                if summary.devices.count == 1, let device = summary.devices.first {
                    singleDeviceLayout(device)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 340, maximum: 600), spacing: 10, alignment: .top)],
                        spacing: 10
                    ) {
                        ForEach(summary.devices) { device in
                            deviceCard(device, showTrendChart: false)
                        }
                    }

                    if gpuHistoryPoints.count >= 2 {
                        gpuTrendChart(minHeight: 92, fillAvailable: false)
                    }
                }
            }
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width >= 620
            } action: { wide in
                if wide != isSideBySide {
                    isSideBySide = wide
                }
            }
        }
    }

    private var headerTitle: String {
        if summary.devices.count == 1, let first = summary.devices.first {
            return "GPU（\(first.kind.displayLabel)）"
        }
        return "GPU"
    }

    @ViewBuilder
    private func singleDeviceLayout(_ device: GPUDeviceMetrics) -> some View {
        if isSideBySide {
            HStack(alignment: .top, spacing: 14) {
                deviceCard(device, showTrendChart: false)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("实时占用趋势")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let util = device.utilizationPercent {
                            Text(formatPercent(util))
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(usageColor(util))
                        }
                    }
                    gpuTrendChart(minHeight: 112, fillAvailable: true)
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                deviceCard(device, showTrendChart: false)
                gpuTrendChart(minHeight: 112, fillAvailable: false)
            }
        }
    }

    private func deviceCard(_ device: GPUDeviceMetrics, showTrendChart: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            // Identity row: Model + Kind (核显/独显) + Vendor + SR-IOV + Source
            HStack(alignment: .center, spacing: 6) {
                Text(device.name)
                    .font(AppTypography.cardHostTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                badgePill(device.kind.displayLabel, tint: device.kind == .integrated ? .teal : .purple)

                if let vfCount = device.sriovVFCount, vfCount > 0 {
                    badgePill("SR-IOV · \(vfCount) VF", tint: .blue)
                }

                Spacer(minLength: 4)

                badgePill(device.telemetrySource.badgeLabel, tint: .secondary)
                    .help(telemetrySourceTooltip(device.telemetrySource))
            }

            // Headline Utilization + Telemetry Specs
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let util = device.utilizationPercent {
                    Text(formatPercent(util))
                        .font(AppTypography.kpiHero)
                        .foregroundStyle(usageColor(util))
                        .monospacedDigit()
                } else {
                    Text("--")
                        .font(AppTypography.kpiHero)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                HStack(spacing: 10) {
                    if let clock = device.clockMHz {
                        let freqText: String = {
                            if let maxClock = device.maxClockMHz, maxClock > 0 {
                                return "\(Int(clock.rounded())) / \(Int(maxClock.rounded())) MHz"
                            }
                            return "\(Int(clock.rounded())) MHz"
                        }()
                        metaChip(icon: "waveform.path.ecg", label: freqText)
                    }
                    if let power = device.powerWatts {
                        metaChip(icon: "bolt.fill", label: "\(MetricFormatters.formatFixed(power, decimals: 1)) W")
                    }
                    if let temp = device.temperatureCelsius {
                        metaChip(
                            icon: "thermometer.medium",
                            label: "\(Int(temp.rounded()))°C",
                            tint: temp >= 82 ? .red : (temp >= 70 ? .orange : .secondary)
                        )
                    }
                }
            }

            // Per-engine utilization bars (e.g. Intel 3D/Render & Video QSV/VAAPI transcoding)
            if !device.engines.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(device.engines) { engine in
                        HStack(spacing: 8) {
                            Text(engine.name)
                                .font(AppTypography.fieldLabel)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .leading)
                                .lineLimit(1)

                            progressBar(
                                ratio: engine.utilizationPercent / 100.0,
                                tint: engineTint(engine.id, percent: engine.utilizationPercent)
                            )

                            Text(formatPercent(engine.utilizationPercent))
                                .font(AppTypography.codeMeta)
                                .foregroundStyle(.primary)
                                .frame(width: 56, alignment: .trailing)
                                .monospacedDigit()
                        }
                    }
                }
            }

            // Memory bar (Dedicated VRAM for dGPU/APU or DRM Shared Resident Memory for iGPU)
            if let used = device.memoryUsedBytes, let total = device.memoryTotalBytes, total > 0 {
                let pct = (Double(used) / Double(total)) * 100.0
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(device.memoryIsShared ? "共享显存 (GTT)" : "显存 (VRAM)")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(formatBytes(used)) / \(formatBytes(total)) (\(formatPercent(pct, decimals: 0)))")
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.primary)
                    }
                    progressBar(ratio: pct / 100.0, tint: usageColor(pct))
                }
            } else if let sharedUsed = device.memoryUsedBytes, sharedUsed > 0 {
                HStack {
                    Text("共享显存驻留")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatBytes(sharedUsed))
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.primary)
                }
            }

            // Optional PCI / Driver / Note footer
            HStack(spacing: 8) {
                if let driver = device.driver {
                    Text("驱动 \(driver)")
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.tertiary)
                }
                Text(device.id)
                    .font(AppTypography.microBadge)
                    .foregroundStyle(.tertiary)
                    .monospaced()
                if let note = device.telemetryNote, !note.isEmpty {
                    Spacer(minLength: 4)
                    Text(note)
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.secondary)
                }
            }

            if showTrendChart {
                gpuTrendChart(minHeight: 88, fillAvailable: false)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
        )
    }

    private func gpuTrendChart(minHeight: CGFloat, fillAvailable: Bool) -> some View {
        let points = gpuHistoryPoints
        return Group {
            if points.count < 2 {
                DetailChartEmptyPlaceholder(message: "正在积累 GPU 趋势数据…")
                    .frame(
                        minHeight: minHeight,
                        idealHeight: minHeight,
                        maxHeight: fillAvailable ? .infinity : minHeight
                    )
            } else {
                LightweightTimeSeriesChart(
                    history: points,
                    xDomain: xDomain,
                    fixedYMax: 100,
                    timeRange: timeRange,
                    yLabelWidth: 34,
                    yLabel: { "\(Int($0))%" },
                    series: [
                        LightweightChartSeries(
                            color: .teal,
                            lineWidth: 1.75,
                            fillTopOpacity: 0.24,
                            value: { $0.gpuUtilPercent ?? 0 }
                        )
                    ]
                ) { point in
                    HStack(spacing: 6) {
                        Text(DetailDashboardHelpers.formatPreciseTime(point.timestamp))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("GPU \(formatPercent(point.gpuUtilPercent ?? 0))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.teal)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                    )
                }
                .transaction { $0.animation = nil }
                .frame(
                    minHeight: minHeight,
                    idealHeight: minHeight,
                    maxHeight: fillAvailable ? .infinity : minHeight
                )
            }
        }
    }

    private func progressBar(ratio: Double, tint: Color) -> some View {
        let clamped = min(1.0, max(0.0, ratio))
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.08))
            if clamped > 0.002 {
                Capsule()
                    .fill(tint.gradient)
                    .scaleEffect(x: max(0.015, clamped), y: 1, anchor: .leading)
            }
        }
        .clipShape(Capsule())
        .frame(height: 6)
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(AppTypography.microBadge)
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                (tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.14)),
                in: Capsule()
            )
    }

    private func metaChip(icon: String, label: String, tint: Color = .secondary) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundStyle(tint)
            Text(label)
                .font(AppTypography.codeMeta)
                .foregroundStyle(tint == .secondary ? .primary : tint)
                .monospacedDigit()
        }
    }

    private func usageColor(_ percent: Double) -> Color {
        if percent >= 88 { return .red }
        if percent >= 68 { return .orange }
        return .teal
    }

    private func engineTint(_ id: String, percent: Double) -> Color {
        if percent >= 88 { return .red }
        switch id {
        case "vcs": return .purple
        case "vecs": return .indigo
        case "bcs": return .cyan
        case "ccs": return .orange
        default: return .teal
        }
    }

    private func telemetrySourceTooltip(_ source: GPUTelemetrySource) -> String {
        switch source {
        case .intelGpuTop:
            return "数据源：intel_gpu_top 硬件 PMU 计数器（覆盖宿主机与 SR-IOV 虚拟机）"
        case .drmFdinfo:
            return "数据源：Linux 内核 DRM fdinfo（零外部工具依赖，精确分引擎采样）"
        case .intelRc6:
            return "数据源：Linux 内核 rc6_residency_ms 硬件活跃度（零外部工具依赖）"
        case .amdSysfs:
            return "数据源：amdgpu 内核 sysfs（零外部工具依赖）"
        case .nvidiaSmi:
            return "数据源：nvidia-smi (NVML)"
        case .freqOnly:
            return "数据源：内核 GPU 实时频率"
        }
    }
}

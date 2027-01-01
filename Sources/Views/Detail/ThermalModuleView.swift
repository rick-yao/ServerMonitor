import SwiftUI

/// Compact hardware thermal sensor card shown on hosts that expose temperature telemetry
/// (Linux hwmon/thermal_zone, local Mac Apple Silicon IOHID / Intel SMC, GPU thermal sensors).
struct ThermalModuleView: View {
    let thermal: ThermalMetrics

    private var sensorsToDisplay: [ThermalSensorReading] {
        if !thermal.sensors.isEmpty {
            return thermal.sensors
        }
        var fallback: [ThermalSensorReading] = []
        if let cpu = thermal.cpuCelsius {
            fallback.append(ThermalSensorReading(id: "cpu", name: "CPU", category: .cpu, celsius: cpu))
        }
        if let gpu = thermal.gpuCelsius {
            fallback.append(ThermalSensorReading(id: "gpu", name: "GPU", category: .gpu, celsius: gpu))
        }
        if let sys = thermal.systemCelsius {
            fallback.append(ThermalSensorReading(id: "sys", name: "系统", category: .motherboard, celsius: sys))
        }
        return fallback
    }

    var body: some View {
        DetailCardContainer {
            VStack(alignment: .leading, spacing: 9) {
                DetailSectionHeader(title: "系统温度", systemImage: "thermometer.medium") {
                    HStack(spacing: 6) {
                        if sensorsToDisplay.count > 1 {
                            Text("\(sensorsToDisplay.count) 路传感器")
                                .font(AppTypography.microBadge)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                        }
                        if let maxTemp = thermal.maxCelsius {
                            let color = MetricPalette.temperatureColor(maxTemp)
                            Text("最高 \(formatTemperature(maxTemp))")
                                .font(AppTypography.pillValue)
                                .foregroundStyle(color)
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(color.opacity(0.12), in: Capsule())
                        }
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 168, maximum: 260), spacing: 8, alignment: .top)],
                    spacing: 8
                ) {
                    ForEach(sensorsToDisplay) { sensor in
                        sensorTile(sensor)
                    }
                }
            }
        }
    }

    private func sensorTile(_ sensor: ThermalSensorReading) -> some View {
        let color = MetricPalette.temperatureColor(sensor.celsius)
        let scaleMax = max(100.0, sensor.criticalCelsius ?? 100.0)
        let ratio = min(1.0, max(0.0, sensor.celsius / scaleMax))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: iconName(for: sensor.category))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 15, alignment: .center)

                Text(sensor.name)
                    .font(AppTypography.fieldLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(formatTemperature(sensor.celsius))
                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(height: 19)

            CapsuleProgressBar(ratio: ratio, tint: color, height: 5, useGradient: true)

            HStack(spacing: 4) {
                Text(sensor.category.displayName)
                    .font(AppTypography.microBadge)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let crit = sensor.criticalCelsius, crit > 0 {
                    Text("阈值 \(formatTemperature(crit))")
                        .font(AppTypography.microBadge)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .frame(height: 14)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66, alignment: .topLeading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(sensor.celsius >= 65 ? 0.28 : 0.08), lineWidth: 0.75)
        )
        .help(sensorTooltip(sensor))
    }

    private func iconName(for category: ThermalSensorCategory) -> String {
        switch category {
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .disk: return "internaldrive"
        case .motherboard: return "memorychip"
        case .battery: return "battery.75percent"
        case .other: return "thermometer.medium"
        }
    }

    private func sensorTooltip(_ sensor: ThermalSensorReading) -> String {
        var text = "\(sensor.name)：\(formatTemperature(sensor.celsius, decimals: 1))"
        if let crit = sensor.criticalCelsius {
            text += "（临界阈值 \(formatTemperature(crit))）"
        }
        return text
    }
}

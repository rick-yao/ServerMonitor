import Foundation

/// Pure zero-bridging formatting helpers for metrics in Simplified Chinese and concise technical notation.
///
/// Avoids `String(format:)` (which bridges through Objective-C `NSString` / `CFStringCreateWithFormat`)
/// and per-call `Locale`/`FormatStyle` allocations on hot UI and telemetry formatting paths.
public enum MetricFormatters {
    private static let binaryUnits = ["B", "KB", "MB", "GB", "TB", "PB"]
    private static let bitSpeedUnits = ["bps", "Kbps", "Mbps", "Gbps", "Tbps"]
    private static let byteSpeedUnits = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]

    /// Pure-Swift fixed-point ASCII decimal formatter matching `%.Nf` semantics without `NSString` bridging.
    @inline(__always)
    public static func formatFixed(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else {
            return decimals <= 0 ? "0" : "0." + String(repeating: "0", count: decimals)
        }
        let d = max(0, min(6, decimals))
        let isNeg = value < 0
        let absVal = isNeg ? -value : value

        if d == 0 {
            let rounded = absVal.rounded()
            guard rounded < Double(Int64.max) else { return "\(Int64.max)" }
            let intVal = UInt64(rounded)
            return (isNeg && intVal > 0) ? "-\(intVal)" : "\(intVal)"
        }

        let scale: UInt64
        switch d {
        case 1: scale = 10
        case 2: scale = 100
        case 3: scale = 1_000
        case 4: scale = 10_000
        case 5: scale = 100_000
        default: scale = 1_000_000
        }

        let scaledDouble = (absVal * Double(scale)).rounded()
        guard scaledDouble < Double(UInt64.max / 2) else {
            return String(format: "%.\(d)f", value)
        }
        let scaled = UInt64(scaledDouble)
        let whole = scaled / scale
        let frac = scaled % scale

        // Stack-allocated ASCII buffer (max ~32 bytes) -> single String init
        var buf: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        return withUnsafeMutableBytes(of: &buf) { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            var idx = 32

            // Fractional digits (right to left, zero-padded to `d`)
            var f = frac
            for _ in 0..<d {
                idx &-= 1
                ptr[idx] = 48 &+ UInt8(f % 10)
                f /= 10
            }

            idx &-= 1
            ptr[idx] = 46 // '.'

            // Whole digits (right to left)
            var w = whole
            if w == 0 {
                idx &-= 1
                ptr[idx] = 48
            } else {
                while w > 0 {
                    idx &-= 1
                    ptr[idx] = 48 &+ UInt8(w % 10)
                    w /= 10
                }
            }

            if isNeg && scaled > 0 {
                idx &-= 1
                ptr[idx] = 45 // '-'
            }

            return String(decoding: UnsafeBufferPointer(start: ptr.baseAddress! + idx, count: 32 - idx), as: UTF8.self)
        }
    }

    /// Formats a byte count using base-1024 units (`B`, `KB`, `MB`, `GB`, `TB`, `PB`).
    @inline(__always)
    public static func formatBytes(_ bytes: UInt64) -> String {
        formatBytes(Double(bytes))
    }

    /// Formats a floating-point byte count using base-1024 units.
    public static func formatBytes(_ bytes: Double) -> String {
        guard bytes.isFinite, bytes > 0 else { return "0 B" }
        var value = bytes
        var unitIndex = 0
        while value >= 1024.0 && unitIndex < 5 {
            value *= (1.0 / 1024.0)
            unitIndex &+= 1
        }
        let unit = binaryUnits[unitIndex]
        if unitIndex == 0 || value >= 100 {
            return "\(formatFixed(value, decimals: 0)) \(unit)"
        }
        if value >= 10 {
            return "\(formatFixed(value, decimals: 1)) \(unit)"
        }
        return "\(formatFixed(value, decimals: 2)) \(unit)"
    }

    /// Formats throughput (`bytesPerSec`) as either `KB/s / MB/s` or `Kbps / Mbps`.
    public static func formatSpeed(_ bytesPerSec: Double, unit: SpeedUnit = .bytesPerSec) -> String {
        guard bytesPerSec.isFinite, bytesPerSec > 0 else {
            return unit == .bytesPerSec ? "0 B/s" : "0 bps"
        }

        switch unit {
        case .bytesPerSec:
            var value = bytesPerSec
            var unitIndex = 0
            while value >= 1024.0 && unitIndex < 4 {
                value *= (1.0 / 1024.0)
                unitIndex &+= 1
            }
            let suffix = byteSpeedUnits[unitIndex]
            let decimals = (unitIndex == 0 || value >= 100) ? 0 : 1
            return "\(formatFixed(value, decimals: decimals)) \(suffix)"

        case .bitsPerSec:
            var value = bytesPerSec * 8.0
            var unitIndex = 0
            while value >= 1000.0 && unitIndex < 4 {
                value *= 0.001
                unitIndex &+= 1
            }
            let suffix = bitSpeedUnits[unitIndex]
            let decimals = (unitIndex == 0 || value >= 100) ? 0 : 1
            return "\(formatFixed(value, decimals: decimals)) \(suffix)"
        }
    }

    /// Formats a percentage clamped to `[0, 100]` (or raw value if >100 for multi-core CPU processes).
    @inline(__always)
    public static func formatPercent(_ value: Double, decimals: Int = 1, clampTo100: Bool = false) -> String {
        guard value.isFinite else { return "0.0%" }
        let adjusted = clampTo100 ? min(100, max(0, value)) : max(0, value)
        return "\(formatFixed(adjusted, decimals: max(0, decimals)))%"
    }

    /// Formats Linux uptime seconds in concise Simplified Chinese (e.g. `14 天 6 小时 23 分`).
    public static func formatUptime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let totalSeconds = Int(seconds)
        if totalSeconds < 60 {
            return "< 1 分钟"
        }
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3_600
        let minutes = (totalSeconds % 3_600) / 60

        if days > 0 {
            return "\(days) 天 \(hours) 小时 \(minutes) 分"
        }
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分"
        }
        return "\(minutes) 分钟"
    }

    /// Formats SSH/network latency in milliseconds.
    @inline(__always)
    public static func formatLatency(_ ms: Double?) -> String {
        guard let ms, ms.isFinite, ms >= 0 else { return "--" }
        if ms < 10 {
            return "\(formatFixed(ms, decimals: 1)) ms"
        }
        return "\(formatFixed(ms, decimals: 0)) ms"
    }

    /// Formats integer counts (processes, threads, cores) with ASCII comma grouping (zero Locale overhead).
    public static func formatCount(_ count: Int) -> String {
        let isNeg = count < 0
        var n: UInt64 = count == Int.min ? UInt64(Int.max) &+ 1 : UInt64(abs(count))
        if n < 1_000 {
            return "\(count)"
        }

        var buf: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        return withUnsafeMutableBytes(of: &buf) { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            var idx = 32
            var digitsInGroup = 0

            while n > 0 {
                if digitsInGroup == 3 {
                    idx &-= 1
                    ptr[idx] = 44 // ','
                    digitsInGroup = 0
                }
                idx &-= 1
                ptr[idx] = 48 &+ UInt8(n % 10)
                n /= 10
                digitsInGroup &+= 1
            }

            if isNeg {
                idx &-= 1
                ptr[idx] = 45 // '-'
            }

            return String(decoding: UnsafeBufferPointer(start: ptr.baseAddress! + idx, count: 32 - idx), as: UTF8.self)
        }
    }

    /// Formats load averages as `0.42 / 0.38 / 0.31`.
    @inline(__always)
    public static func formatLoadAverage(_ load1: Double, _ load5: Double, _ load15: Double) -> String {
        "\(formatFixed(load1, decimals: 2)) / \(formatFixed(load5, decimals: 2)) / \(formatFixed(load15, decimals: 2))"
    }

    /// Formats a hardware temperature in degrees Celsius (e.g. `48°C` or `48.5°C`), or `--` when unavailable.
    @inline(__always)
    public static func formatTemperature(_ celsius: Double?, decimals: Int = 0) -> String {
        guard let celsius, celsius.isFinite else { return "--" }
        return "\(formatFixed(celsius, decimals: max(0, decimals)))°C"
    }
}

// MARK: - Top-Level Convenience Functions

@inline(__always)
public func formatBytes(_ bytes: UInt64) -> String {
    MetricFormatters.formatBytes(bytes)
}

@inline(__always)
public func formatBytes(_ bytes: Double) -> String {
    MetricFormatters.formatBytes(bytes)
}

@inline(__always)
public func formatSpeed(_ bytesPerSec: Double, unit: SpeedUnit = .bytesPerSec) -> String {
    MetricFormatters.formatSpeed(bytesPerSec, unit: unit)
}

@inline(__always)
public func formatPercent(_ value: Double, decimals: Int = 1) -> String {
    MetricFormatters.formatPercent(value, decimals: decimals)
}

@inline(__always)
public func formatUptime(_ seconds: Double) -> String {
    MetricFormatters.formatUptime(seconds)
}

@inline(__always)
public func formatLatency(_ ms: Double?) -> String {
    MetricFormatters.formatLatency(ms)
}

@inline(__always)
public func formatCount(_ count: Int) -> String {
    MetricFormatters.formatCount(count)
}

@inline(__always)
public func formatTemperature(_ celsius: Double?, decimals: Int = 0) -> String {
    MetricFormatters.formatTemperature(celsius, decimals: decimals)
}

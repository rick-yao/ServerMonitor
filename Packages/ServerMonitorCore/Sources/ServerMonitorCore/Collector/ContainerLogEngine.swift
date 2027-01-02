import Darwin
import Foundation

// MARK: - Container Log Line Model

/// Lightweight severity classification inferred in a single ASCII scan for subtle log tinting.
public enum ContainerLogLevel: UInt8, Hashable, Sendable {
    case normal = 0
    case debug = 1
    case warning = 2
    case error = 3
}

/// One parsed, ANSI-stripped line from `docker logs -f` / `podman logs -f`.
public struct ContainerLogLine: Identifiable, Hashable, Sendable {
    public let id: UInt64
    /// Compact `HH:mm:ss.SSS` timestamp extracted from Docker/Podman `--timestamps` prefix, if present.
    public let shortTimestamp: String?
    /// Full ISO-8601 timestamp string if present.
    public let rawTimestamp: String?
    /// Clean ANSI-free log message.
    public let message: String
    public let level: ContainerLogLevel

    public init(
        id: UInt64,
        shortTimestamp: String? = nil,
        rawTimestamp: String? = nil,
        message: String,
        level: ContainerLogLevel = .normal
    ) {
        self.id = id
        self.shortTimestamp = shortTimestamp
        self.rawTimestamp = rawTimestamp
        self.message = message
        self.level = level
    }

    public func formattedLine(showTimestamps: Bool) -> String {
        if showTimestamps, let ts = shortTimestamp, !ts.isEmpty {
            return "\(ts)  \(message)"
        }
        return message
    }
}

// MARK: - High-Throughput UTF-8 Byte-Level Log Framer

/// Zero-ObjC single-pass UTF-8 byte-level log line framer with ANSI stripping,
/// ISO-8601 timestamp extraction, and line-length clamping (protects UI against 1MB minified JSON lines).
public struct ContainerLogFramer: Sendable {
    public static let defaultMaxLineBytes = 16_384

    private var pendingBytes: [UInt8] = []
    private var nextLineID: UInt64 = 1
    private let maxLineBytes: Int

    public init(maxLineBytes: Int = defaultMaxLineBytes) {
        self.maxLineBytes = max(256, maxLineBytes)
        self.pendingBytes.reserveCapacity(4096)
    }

    /// Consumes an arbitrary raw UTF-8 chunk and returns all complete parsed lines.
    public mutating func append(_ chunk: Data) -> [ContainerLogLine] {
        guard !chunk.isEmpty else { return [] }
        pendingBytes.append(contentsOf: chunk)

        var output: [ContainerLogLine] = []
        let total = pendingBytes.count
        var consumed = 0

        pendingBytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var pos = 0
            while pos < total {
                if let nlPtr = memchr(base + pos, 0x0A, total - pos) {
                    let nlIdx = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
                    let lineEnd = (nlIdx > pos && base[nlIdx - 1] == 0x0D) ? (nlIdx - 1) : nlIdx
                    let parsed = Self.parseLine(
                        base: base,
                        start: pos,
                        end: lineEnd,
                        maxBytes: maxLineBytes,
                        id: nextLineID
                    )
                    nextLineID &+= 1
                    output.append(parsed)
                    pos = nlIdx + 1
                    consumed = pos
                } else {
                    // If a single line without newline exceeds `maxLineBytes`, emit a clamped segment now
                    // so pending memory never grows unbounded.
                    let remaining = total - pos
                    if remaining >= maxLineBytes {
                        let parsed = Self.parseLine(
                            base: base,
                            start: pos,
                            end: pos + maxLineBytes,
                            maxBytes: maxLineBytes,
                            id: nextLineID
                        )
                        nextLineID &+= 1
                        output.append(parsed)
                        pos += maxLineBytes
                        consumed = pos
                    } else {
                        break
                    }
                }
            }
        }

        if consumed > 0 {
            if consumed >= pendingBytes.count {
                pendingBytes.removeAll(keepingCapacity: true)
            } else {
                pendingBytes.removeFirst(consumed)
            }
        }

        return output
    }

    /// Flushes any trailing unterminated partial line when the stream ends.
    public mutating func flush() -> [ContainerLogLine] {
        guard !pendingBytes.isEmpty else { return [] }
        let line: ContainerLogLine = pendingBytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return ContainerLogLine(id: nextLineID, message: "")
            }
            var end = buf.count
            if end > 0 && base[end - 1] == 0x0D {
                end -= 1
            }
            return Self.parseLine(
                base: base,
                start: 0,
                end: end,
                maxBytes: maxLineBytes,
                id: nextLineID
            )
        }
        nextLineID &+= 1
        pendingBytes.removeAll(keepingCapacity: false)
        return [line]
    }

    public mutating func reset() {
        pendingBytes.removeAll(keepingCapacity: true)
        nextLineID = 1
    }

    // MARK: - Single-Pass Line Parsing

    private static func parseLine(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        maxBytes: Int,
        id: UInt64
    ) -> ContainerLogLine {
        let clampedEnd = min(end, start + maxBytes)
        let length = clampedEnd - start
        guard length > 0 else {
            return ContainerLogLine(id: id, message: "")
        }

        // Fast-path ANSI escape check: scan for 0x1B (ESC).
        let hasEscape = memchr(base + start, 0x1B, length) != nil
        let cleanBytes: [UInt8]
        if hasEscape {
            cleanBytes = stripANSISequences(base: base, start: start, end: clampedEnd)
        } else {
            cleanBytes = Array(UnsafeBufferPointer(start: base + start, count: length))
        }

        let cleanCount = cleanBytes.count
        guard cleanCount > 0 else {
            return ContainerLogLine(id: id, message: "")
        }

        // Detect Docker/Podman `--timestamps` ISO-8601 prefix: `YYYY-MM-DDTHH:MM:SS... `
        var shortTS: String?
        var rawTS: String?
        var msgStart = 0

        if cleanCount >= 20,
           isDigit(cleanBytes[0]), isDigit(cleanBytes[1]), isDigit(cleanBytes[2]), isDigit(cleanBytes[3]),
           cleanBytes[4] == 0x2D, // '-'
           cleanBytes[7] == 0x2D, // '-'
           (cleanBytes[10] == 0x54 || cleanBytes[10] == 0x20), // 'T' or ' '
           cleanBytes[13] == 0x3A, // ':'
           cleanBytes[16] == 0x3A // ':'
        {
            var sp = 19
            let limit = min(cleanCount, 42)
            while sp < limit && cleanBytes[sp] != 0x20 && cleanBytes[sp] != 0x09 {
                sp += 1
            }
            if sp < cleanCount && (cleanBytes[sp] == 0x20 || cleanBytes[sp] == 0x09) {
                rawTS = String(decoding: cleanBytes[0..<sp], as: UTF8.self)
                // Compact HH:mm:ss.SSS (if fractional seconds present, keep 3 digits)
                if sp >= 23 && cleanBytes[19] == 0x2E {
                    let fracEnd = min(sp, 23)
                    shortTS = String(decoding: cleanBytes[11..<fracEnd], as: UTF8.self)
                } else {
                    shortTS = String(decoding: cleanBytes[11..<19], as: UTF8.self)
                }
                msgStart = sp + 1
            }
        }

        let message: String
        if msgStart < cleanCount {
            if end > clampedEnd {
                message = String(decoding: cleanBytes[msgStart..<cleanCount], as: UTF8.self) + " …"
            } else {
                message = String(decoding: cleanBytes[msgStart..<cleanCount], as: UTF8.self)
            }
        } else {
            message = ""
        }

        let level = detectLogLevel(cleanBytes, from: msgStart)

        return ContainerLogLine(
            id: id,
            shortTimestamp: shortTS,
            rawTimestamp: rawTS,
            message: message,
            level: level
        )
    }

    /// Strips CSI (`ESC [ ... final`) and OSC (`ESC ] ... BEL/ST`) ANSI escape sequences in O(N).
    public static func stripANSISequences(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        var i = start
        while i < end {
            let b = base[i]
            if b == 0x1B { // ESC
                if i + 1 < end {
                    let next = base[i + 1]
                    if next == 0x5B { // '[' CSI sequence
                        i += 2
                        while i < end {
                            let c = base[i]
                            i += 1
                            if c >= 0x40 && c <= 0x7E {
                                break
                            }
                        }
                        continue
                    } else if next == 0x5D { // ']' OSC sequence
                        i += 2
                        while i < end {
                            let c = base[i]
                            if c == 0x07 { // BEL
                                i += 1
                                break
                            }
                            if c == 0x1B && i + 1 < end && base[i + 1] == 0x5C { // ST
                                i += 2
                                break
                            }
                            i += 1
                        }
                        continue
                    } else {
                        i += 2
                        continue
                    }
                }
                i += 1
                continue
            }
            if b == 0x0D { // Strip stray carriage returns inside progress bars
                i += 1
                continue
            }
            out.append(b)
            i += 1
        }
        return out
    }

    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    /// Fast ASCII scan over the first 96 bytes of the message to classify error / warning / debug.
    private static func detectLogLevel(_ bytes: [UInt8], from start: Int) -> ContainerLogLevel {
        let count = bytes.count
        let end = min(count, start + 96)
        guard end > start else { return .normal }

        // Check for common uppercase/lowercase tokens without allocating any String.
        if containsASCIIToken(bytes, start: start, end: end, token: [0x45, 0x52, 0x52, 0x4F, 0x52]) // ERROR
            || containsASCIIToken(bytes, start: start, end: end, token: [0x46, 0x41, 0x54, 0x41, 0x4C]) // FATAL
            || containsASCIIToken(bytes, start: start, end: end, token: [0x50, 0x41, 0x4E, 0x49, 0x43]) // PANIC
            || containsASCIIToken(bytes, start: start, end: end, token: [0x5B, 0x45, 0x52, 0x52, 0x5D]) // [ERR]
        {
            return .error
        }

        if containsASCIIToken(bytes, start: start, end: end, token: [0x57, 0x41, 0x52, 0x4E]) { // WARN
            return .warning
        }

        if containsASCIIToken(bytes, start: start, end: end, token: [0x44, 0x45, 0x42, 0x55, 0x47]) // DEBUG
            || containsASCIIToken(bytes, start: start, end: end, token: [0x54, 0x52, 0x41, 0x43, 0x45]) // TRACE
        {
            return .debug
        }

        return .normal
    }

    private static func containsASCIIToken(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        token: [UInt8]
    ) -> Bool {
        let tLen = token.count
        guard end - start >= tLen else { return false }
        let lastStart = end - tLen
        var i = start
        while i <= lastStart {
            var matched = true
            for j in 0..<tLen {
                var b = bytes[i + j]
                if b >= 0x61 && b <= 0x7A { b &-= 32 } // ASCII to upper
                if b != token[j] {
                    matched = false
                    break
                }
            }
            if matched {
                return true
            }
            i += 1
        }
        return false
    }
}

// MARK: - Coalescing Ring-Buffer Log Stream Engine

/// Bounded-memory, coalesced batch snapshot emitted at ~16Hz max to protect the UI thread from log floods.
public struct ContainerLogBatch: Sendable {
    public let lines: [ContainerLogLine]
    public let totalReceivedCount: UInt64
    public let droppedCount: UInt64
    public let appendedCount: Int

    public init(
        lines: [ContainerLogLine],
        totalReceivedCount: UInt64,
        droppedCount: UInt64,
        appendedCount: Int
    ) {
        self.lines = lines
        self.totalReceivedCount = totalReceivedCount
        self.droppedCount = droppedCount
        self.appendedCount = appendedCount
    }
}

/// Background actor that absorbs high-frequency raw log chunks, maintains a fixed-capacity
/// `RingBuffer<ContainerLogLine>`, and flushes coalesced updates on a configurable interval (default 60ms).
public actor ContainerLogStreamCoordinator {
    private var framer = ContainerLogFramer()
    private var buffer: RingBuffer<ContainerLogLine>
    private let capacity: Int
    private let coalesceIntervalNanoseconds: UInt64

    private var totalReceived: UInt64 = 0
    private var droppedCount: UInt64 = 0
    private var pendingAppendedSinceLastEmit: Int = 0
    private var lastEmitInstant: ContinuousClock.Instant?

    public init(
        capacity: Int = 3_000,
        coalesceMilliseconds: Int = 60
    ) {
        self.capacity = max(200, capacity)
        self.buffer = RingBuffer(capacity: max(200, capacity))
        self.coalesceIntervalNanoseconds = UInt64(max(16, coalesceMilliseconds)) * 1_000_000
    }

    public func clear() {
        buffer.removeAll(keepingCapacity: true)
        pendingAppendedSinceLastEmit = 0
        droppedCount = 0
        totalReceived = 0
        lastEmitInstant = nil
    }

    /// Consumes a raw byte chunk into the bounded ring buffer.
    /// Returns a coalesced batch if enough time has elapsed since the previous emit.
    public func ingest(_ chunk: Data, forceEmit: Bool = false) -> ContainerLogBatch? {
        let newLines = framer.append(chunk)
        appendLines(newLines)
        return emitIfDue(force: forceEmit)
    }

    /// Flushes any trailing unterminated bytes and returns the final batch if dirty.
    public func finish() -> ContainerLogBatch? {
        let trailing = framer.flush()
        appendLines(trailing)
        return emitIfDue(force: true)
    }

    /// Forces an emit if there are un-flushed lines buffered since the last coalesced emit.
    public func flushPendingIfNeeded() -> ContainerLogBatch? {
        guard pendingAppendedSinceLastEmit > 0 else { return nil }
        return emitIfDue(force: true)
    }

    public func currentLines() -> [ContainerLogLine] {
        buffer.elements
    }

    /// Background keyword filtering returning matching lines without touching the main thread.
    public func filteredLines(matching query: String) -> [ContainerLogLine] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return buffer.elements }
        return buffer.elements.filter {
            $0.message.localizedStandardContains(trimmed)
                || ($0.shortTimestamp?.localizedStandardContains(trimmed) ?? false)
        }
    }

    private func appendLines(_ lines: [ContainerLogLine]) {
        guard !lines.isEmpty else { return }
        for line in lines {
            if buffer.count >= capacity {
                droppedCount &+= 1
            }
            buffer.append(line)
            totalReceived &+= 1
            pendingAppendedSinceLastEmit &+= 1
        }
    }

    private func emitIfDue(force: Bool) -> ContainerLogBatch? {
        guard pendingAppendedSinceLastEmit > 0 else { return nil }
        let now = ContinuousClock.now
        if !force, let last = lastEmitInstant {
            let elapsed = last.duration(to: now)
            let elapsedNs = UInt64(max(0, elapsed.components.seconds)) * 1_000_000_000
                + UInt64(max(0, elapsed.components.attoseconds / 1_000_000_000))
            if elapsedNs < coalesceIntervalNanoseconds {
                return nil
            }
        }
        lastEmitInstant = now
        let appended = pendingAppendedSinceLastEmit
        pendingAppendedSinceLastEmit = 0
        return ContainerLogBatch(
            lines: buffer.elements,
            totalReceivedCount: totalReceived,
            droppedCount: droppedCount,
            appendedCount: appended
        )
    }
}

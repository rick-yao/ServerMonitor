import Darwin
import Foundation

// MARK: - Reconnect Exponential Backoff

/// Exponential backoff calculator for SSH session auto-reconnect (2s, 4s, 8s, 16s, cap 30s).
public struct ReconnectBackoff: Equatable, Sendable {
    public let initialSeconds: Int
    public let maxSeconds: Int
    public private(set) var attempt: Int = 0

    public init(initialSeconds: Int = 2, maxSeconds: Int = 30) {
        self.initialSeconds = max(1, initialSeconds)
        self.maxSeconds = max(self.initialSeconds, maxSeconds)
    }

    /// Computes the delay in seconds for a 1-based retry attempt without mutating state.
    public func delay(forAttempt attempt: Int) -> Int {
        guard attempt > 0 else { return initialSeconds }
        let shift = min(attempt - 1, 20)
        let multiplier = 1 << shift
        let (candidate, overflow) = initialSeconds.multipliedReportingOverflow(by: multiplier)
        if overflow || candidate > maxSeconds {
            return maxSeconds
        }
        return candidate
    }

    /// Advances the retry counter and returns `(attempt, nextRetrySeconds)`.
    public mutating func nextDelay() -> (attempt: Int, seconds: Int) {
        attempt += 1
        return (attempt, delay(forAttempt: attempt))
    }

    public mutating func reset() {
        attempt = 0
    }
}

// MARK: - Incremental Frame Accumulator

/// Incrementally extracts delimited static and metric frame blocks from arbitrary stdout byte chunks.
///
/// Operates directly on contiguous `[UInt8]` buffers with an amortized O(1) read cursor and
/// raw byte-slice marker matching — zero per-line `String` decoding or `[String]` joining.
/// Shared by both macOS (`/usr/bin/ssh`) and iOS (`swift-nio-ssh` / `Citadel`) sessions.
public struct StreamFrameAccumulator: Sendable {
    public enum ExtractedFrame: Equatable, Sendable {
        case staticBlock(String)
        case metricBlock(String)
    }

    private enum CaptureMode: Sendable {
        case idle
        case staticBlock
        case metricBlock
    }

    public let staticBeginMarker: String
    public let staticEndMarker: String
    public let frameBeginMarker: String
    public let frameEndMarker: String
    public let maxBufferBytes: Int
    public let maxLineBytes: Int

    private let staticBeginBytes: [UInt8]
    private let staticEndBytes: [UInt8]
    private let frameBeginBytes: [UInt8]
    private let frameEndBytes: [UInt8]

    private var pendingBytes: [UInt8] = []
    private var readOffset: Int = 0
    private var captureMode: CaptureMode = .idle
    private var capturedBytes: [UInt8] = []
    private var discardingOversizedLine = false

    public init(
        staticBeginMarker: String = "===SM_STATIC_START===",
        staticEndMarker: String = "===SM_STATIC_END===",
        frameBeginMarker: String = "===SM_FRAME_START===",
        frameEndMarker: String = "===SM_FRAME_END===",
        maxBufferBytes: Int = 2 * 1024 * 1024,
        maxLineBytes: Int = 256 * 1024
    ) {
        self.staticBeginMarker = staticBeginMarker
        self.staticEndMarker = staticEndMarker
        self.frameBeginMarker = frameBeginMarker
        self.frameEndMarker = frameEndMarker
        self.staticBeginBytes = Array(staticBeginMarker.utf8)
        self.staticEndBytes = Array(staticEndMarker.utf8)
        self.frameBeginBytes = Array(frameBeginMarker.utf8)
        self.frameEndBytes = Array(frameEndMarker.utf8)
        self.maxBufferBytes = maxBufferBytes
        self.maxLineBytes = min(maxLineBytes, maxBufferBytes)
        self.pendingBytes.reserveCapacity(8_192)
        self.capturedBytes.reserveCapacity(8_192)
    }

    public mutating func reset() {
        pendingBytes.removeAll(keepingCapacity: false)
        readOffset = 0
        captureMode = .idle
        capturedBytes.removeAll(keepingCapacity: false)
        discardingOversizedLine = false
    }

    public mutating func append(_ chunk: Data) -> [ExtractedFrame] {
        guard !chunk.isEmpty else { return [] }

        var frames: [ExtractedFrame] = []
        let newlineByte: UInt8 = 0x0A

        chunk.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            var inputPos = 0

            if discardingOversizedLine {
                if let nl = Self.indexOfByte(newlineByte, in: base, from: inputPos, end: count) {
                    discardingOversizedLine = false
                    inputPos = nl + 1
                    if inputPos >= count { return }
                } else {
                    return
                }
            }

            let pendingCount = pendingBytes.count - readOffset
            let incomingCount = count - inputPos

            if pendingCount + incomingCount > maxLineBytes {
                if let nl = Self.indexOfByte(newlineByte, in: base, from: inputPos, end: count) {
                    if pendingCount + (nl - inputPos) > maxLineBytes {
                        pendingBytes.removeAll(keepingCapacity: true)
                        readOffset = 0
                        captureMode = .idle
                        capturedBytes.removeAll(keepingCapacity: true)
                        inputPos = nl + 1
                        if inputPos >= count { return }
                    }
                } else {
                    pendingBytes.removeAll(keepingCapacity: true)
                    readOffset = 0
                    captureMode = .idle
                    capturedBytes.removeAll(keepingCapacity: true)
                    discardingOversizedLine = true
                    return
                }
            }

            pendingBytes.append(contentsOf: UnsafeBufferPointer(start: base + inputPos, count: count - inputPos))
        }

        let totalCount = pendingBytes.count
        if totalCount - readOffset > maxBufferBytes {
            pendingBytes.removeAll(keepingCapacity: false)
            readOffset = 0
            captureMode = .idle
            capturedBytes.removeAll(keepingCapacity: false)
            discardingOversizedLine = true
            return frames
        }

        pendingBytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var pos = readOffset
            while pos < totalCount, let nl = Self.indexOfByte(newlineByte, in: base, from: pos, end: totalCount) {
                var lineEnd = nl
                if lineEnd > pos && base[lineEnd - 1] == 0x0D {
                    lineEnd -= 1
                }
                let lineLen = lineEnd - pos
                if lineLen <= maxLineBytes {
                    if let completed = processLineBytes(base: base, start: pos, length: lineLen) {
                        frames.append(completed)
                    }
                } else {
                    captureMode = .idle
                    capturedBytes.removeAll(keepingCapacity: true)
                }
                pos = nl + 1
            }
            readOffset = pos
        }

        if readOffset == pendingBytes.count {
            pendingBytes.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 4_096 && readOffset * 2 >= pendingBytes.count {
            pendingBytes.removeFirst(readOffset)
            readOffset = 0
        }

        if pendingBytes.count - readOffset > maxLineBytes {
            pendingBytes.removeAll(keepingCapacity: true)
            readOffset = 0
            captureMode = .idle
            capturedBytes.removeAll(keepingCapacity: true)
            discardingOversizedLine = true
        }

        return frames
    }

    public mutating func flush() -> [ExtractedFrame] {
        let remaining = pendingBytes.count - readOffset
        guard remaining > 0 else { return [] }
        let start = readOffset
        var end = pendingBytes.count
        if end > start && pendingBytes[end - 1] == 0x0D {
            end -= 1
        }
        let completed: ExtractedFrame? = pendingBytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return processLineBytes(base: base, start: start, length: end - start)
        }
        pendingBytes.removeAll(keepingCapacity: false)
        readOffset = 0
        return completed.map { [$0] } ?? []
    }

    @inline(__always)
    private static func indexOfByte(
        _ needle: UInt8,
        in base: UnsafePointer<UInt8>,
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end else { return nil }
        if let found = memchr(base + start, Int32(needle), end - start) {
            return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
        }
        return nil
    }

    @inline(__always)
    private static func bytesEqual(
        _ base: UnsafePointer<UInt8>,
        start: Int,
        length: Int,
        to marker: [UInt8]
    ) -> Bool {
        guard length == marker.count else { return false }
        return marker.withUnsafeBufferPointer { mBuf in
            guard let mBase = mBuf.baseAddress else { return length == 0 }
            return memcmp(base + start, mBase, length) == 0
        }
    }

    private mutating func processLineBytes(
        base: UnsafePointer<UInt8>,
        start: Int,
        length: Int
    ) -> ExtractedFrame? {
        if length > 0 && base[start] == 0x3D {
            if Self.bytesEqual(base, start: start, length: length, to: frameBeginBytes) {
                captureMode = .metricBlock
                capturedBytes.removeAll(keepingCapacity: true)
                return nil
            }
            if Self.bytesEqual(base, start: start, length: length, to: frameEndBytes) {
                defer {
                    captureMode = .idle
                    capturedBytes.removeAll(keepingCapacity: true)
                }
                if captureMode == .metricBlock {
                    return .metricBlock(String(decoding: capturedBytes, as: UTF8.self))
                }
                return nil
            }
            if Self.bytesEqual(base, start: start, length: length, to: staticBeginBytes) {
                captureMode = .staticBlock
                capturedBytes.removeAll(keepingCapacity: true)
                return nil
            }
            if Self.bytesEqual(base, start: start, length: length, to: staticEndBytes) {
                defer {
                    captureMode = .idle
                    capturedBytes.removeAll(keepingCapacity: true)
                }
                if captureMode == .staticBlock {
                    return .staticBlock(String(decoding: capturedBytes, as: UTF8.self))
                }
                return nil
            }
        }

        guard captureMode != .idle else {
            return nil
        }

        let addition = (capturedBytes.isEmpty ? 0 : 1) + length
        if capturedBytes.count + addition > maxBufferBytes {
            captureMode = .idle
            capturedBytes.removeAll(keepingCapacity: false)
            return nil
        }

        if !capturedBytes.isEmpty {
            capturedBytes.append(0x0A)
        }
        if length > 0 {
            capturedBytes.append(contentsOf: UnsafeBufferPointer(start: base + start, count: length))
        }
        return nil
    }
}

// MARK: - SSH Disconnect Classification

public enum SSHDisconnectClassification: Equatable, Sendable {
    case retryable(String)
    case fatal(String)
}

public enum SSHStderrClassifier {
    public static func classify(stderr: String, exitCode: Int32) -> SSHDisconnectClassification {
        let lower = stderr.lowercased()

        if lower.contains("remote host identification has changed") {
            return .fatal("主机密钥已变更，请检查 ~/.ssh/known_hosts")
        }
        if lower.contains("host key verification failed") {
            return .fatal("主机密钥验证失败，请确认 ~/.ssh/known_hosts 配置")
        }
        if lower.contains("permission denied")
            || lower.contains("authentication failed")
            || lower.contains("too many authentication failures")
            || lower.contains("no more authentication methods") {
            return .fatal("SSH 认证失败，请检查用户名、私钥或密码")
        }
        if lower.contains("bad permissions") || lower.contains("unprotected private key file") {
            return .fatal("私钥文件权限过宽，请执行 chmod 600 后重试")
        }
        if lower.contains("connection refused") {
            return .retryable("连接被拒绝，请检查端口与 SSH 服务")
        }
        if lower.contains("timed out") || lower.contains("timeout") {
            return .retryable("SSH 连接超时")
        }
        if lower.contains("could not resolve hostname")
            || lower.contains("nodename nor servname")
            || lower.contains("name or service not known") {
            return .retryable("无法解析主机名")
        }
        if lower.contains("no route to host") || lower.contains("network is unreachable") {
            return .retryable("网络不可达")
        }
        if lower.contains("connection reset")
            || lower.contains("broken pipe")
            || lower.contains("connection closed")
            || lower.contains("client_loop: send disconnect") {
            return .retryable("SSH 连接已断开")
        }

        if exitCode == 0 {
            return .retryable("SSH 会话已结束，准备重连")
        }
        return .retryable("SSH 连接异常断开（退出码 \(exitCode)）")
    }
}

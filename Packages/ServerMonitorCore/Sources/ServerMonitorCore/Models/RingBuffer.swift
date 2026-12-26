import Foundation

/// Fixed-capacity FIFO circular buffer with O(1) append, zero-optional contiguous storage,
/// direct binary-search windowing, and bounded memory footprint.
public struct RingBuffer<Element: Sendable>: Sendable {
    public let capacity: Int
    private var storage: ContiguousArray<Element>
    /// Index of the oldest element in `storage` when `storage.count == capacity`.
    private var headIndex: Int = 0

    public init(capacity: Int) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.storage = ContiguousArray<Element>()
    }

    @inline(__always)
    public var count: Int {
        storage.count
    }

    @inline(__always)
    public var isEmpty: Bool {
        storage.isEmpty
    }

    @inline(__always)
    public var isFull: Bool {
        storage.count == capacity
    }

    @inline(__always)
    public var first: Element? {
        guard !storage.isEmpty else { return nil }
        return storage[headIndex]
    }

    @inline(__always)
    public var last: Element? {
        guard !storage.isEmpty else { return nil }
        if storage.count < capacity {
            return storage[storage.count - 1]
        }
        let idx = headIndex == 0 ? (capacity - 1) : (headIndex - 1)
        return storage[idx]
    }

    @inline(__always)
    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[headIndex] = element
            headIndex &+= 1
            if headIndex == capacity {
                headIndex = 0
            }
        }
    }

    public mutating func append<S: Sequence>(contentsOf sequence: S) where S.Element == Element {
        for element in sequence {
            append(element)
        }
    }

    public mutating func removeAll(keepingCapacity: Bool = true) {
        storage.removeAll(keepingCapacity: keepingCapacity)
        headIndex = 0
    }

    @inline(__always)
    public subscript(index: Int) -> Element {
        precondition(index >= 0 && index < storage.count, "RingBuffer index out of bounds")
        if storage.count < capacity {
            return storage[index]
        }
        let actual = headIndex + index
        return storage[actual >= capacity ? (actual - capacity) : actual]
    }

    public var elements: [Element] {
        let n = storage.count
        guard n > 0 else { return [] }
        if n < capacity || headIndex == 0 {
            return Array(storage)
        }
        var result: [Element] = []
        result.reserveCapacity(n)
        result.append(contentsOf: storage[headIndex..<n])
        result.append(contentsOf: storage[0..<headIndex])
        return result
    }

    public func suffix(_ maxLength: Int) -> [Element] {
        let n = storage.count
        guard n > 0, maxLength > 0 else { return [] }
        let take = min(n, maxLength)
        return slice(fromLogicalIndex: n - take)
    }

    @inline(__always)
    public func slice(fromLogicalIndex logicalStart: Int) -> [Element] {
        let n = storage.count
        guard logicalStart < n else { return [] }
        let start = max(0, logicalStart)
        let length = n - start

        if n < capacity || headIndex == 0 {
            return Array(storage[start..<n])
        }

        let physStart = headIndex + start
        let wrappedStart = physStart >= capacity ? (physStart - capacity) : physStart

        var result: [Element] = []
        result.reserveCapacity(length)

        let firstPartLen = min(length, capacity - wrappedStart)
        result.append(contentsOf: storage[wrappedStart..<(wrappedStart + firstPartLen)])
        let remainder = length - firstPartLen
        if remainder > 0 {
            result.append(contentsOf: storage[0..<remainder])
        }
        return result
    }
}

extension RingBuffer: Equatable where Element: Equatable {
    public static func == (lhs: RingBuffer<Element>, rhs: RingBuffer<Element>) -> Bool {
        guard lhs.capacity == rhs.capacity, lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] { return false }
        }
        return true
    }
}

extension RingBuffer where Element == TimeSeriesPoint {
    public static let defaultCapacity = 900

    public func suffix(within seconds: TimeInterval, relativeTo now: Date = Date()) -> [TimeSeriesPoint] {
        let n = count
        guard n > 0, seconds > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-seconds)

        if self[n - 1].timestamp < cutoff {
            return []
        }
        if self[0].timestamp >= cutoff {
            return elements
        }

        var lo = 0
        var hi = n - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if self[mid].timestamp < cutoff {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return slice(fromLogicalIndex: lo)
    }

    public func suffix(for range: ChartTimeRange, relativeTo now: Date = Date()) -> [TimeSeriesPoint] {
        suffix(within: range.seconds, relativeTo: now)
    }
}

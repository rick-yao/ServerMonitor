import Foundation

/// Fixed-capacity FIFO circular buffer with O(1) append, zero-optional contiguous storage,
/// direct binary-search windowing, and bounded memory footprint.
struct RingBuffer<Element: Sendable>: Sendable {
    let capacity: Int
    private var storage: ContiguousArray<Element>
    /// Index of the oldest element in `storage` when `storage.count == capacity`.
    private var headIndex: Int = 0

    init(capacity: Int) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.storage = ContiguousArray<Element>()
    }

    @inline(__always)
    var count: Int {
        storage.count
    }

    @inline(__always)
    var isEmpty: Bool {
        storage.isEmpty
    }

    @inline(__always)
    var isFull: Bool {
        storage.count == capacity
    }

    @inline(__always)
    var first: Element? {
        guard !storage.isEmpty else { return nil }
        return storage[headIndex]
    }

    @inline(__always)
    var last: Element? {
        guard !storage.isEmpty else { return nil }
        if storage.count < capacity {
            return storage[storage.count - 1]
        }
        let idx = headIndex == 0 ? (capacity - 1) : (headIndex - 1)
        return storage[idx]
    }

    /// Appends an element in O(1) time, overwriting the oldest element when full.
    @inline(__always)
    mutating func append(_ element: Element) {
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

    /// Appends a sequence of elements in order.
    mutating func append<S: Sequence>(contentsOf sequence: S) where S.Element == Element {
        for element in sequence {
            append(element)
        }
    }

    /// Removes all stored elements while preserving the fixed capacity.
    mutating func removeAll(keepingCapacity: Bool = true) {
        storage.removeAll(keepingCapacity: keepingCapacity)
        headIndex = 0
    }

    /// Zero-based index from oldest (`0`) to newest (`count - 1`).
    @inline(__always)
    subscript(index: Int) -> Element {
        precondition(index >= 0 && index < storage.count, "RingBuffer index out of bounds")
        if storage.count < capacity {
            return storage[index]
        }
        let actual = headIndex + index
        return storage[actual >= capacity ? (actual - capacity) : actual]
    }

    /// Returns elements ordered from oldest to newest using at most two contiguous slice copies.
    var elements: [Element] {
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

    /// Returns the newest `maxLength` elements (oldest to newest) without copying the full buffer.
    func suffix(_ maxLength: Int) -> [Element] {
        let n = storage.count
        guard n > 0, maxLength > 0 else { return [] }
        let take = min(n, maxLength)
        return slice(fromLogicalIndex: n - take)
    }

    /// Copies `[logicalStart..<count]` directly out of the ring buffer using at most two slice copies.
    @inline(__always)
    func slice(fromLogicalIndex logicalStart: Int) -> [Element] {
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
    static func == (lhs: RingBuffer<Element>, rhs: RingBuffer<Element>) -> Bool {
        guard lhs.capacity == rhs.capacity, lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] { return false }
        }
        return true
    }
}

extension RingBuffer where Element == TimeSeriesPoint {
    /// Holds 15 minutes at 1-second sampling (900 points × ~112 bytes ≈ 100 KB per server).
    static let defaultCapacity = 900

    /// Returns points whose timestamps fall within `[now - seconds, now]`, ordered oldest to newest.
    /// Binary-searches directly in circular storage in O(log N) and copies only the matching suffix.
    func suffix(within seconds: TimeInterval, relativeTo now: Date = Date()) -> [TimeSeriesPoint] {
        let n = count
        guard n > 0, seconds > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-seconds)

        // Fast-path checks before binary search
        if self[n - 1].timestamp < cutoff {
            return []
        }
        if self[0].timestamp >= cutoff {
            return elements
        }

        var low = 0
        var high = n
        while low < high {
            let mid = (low + high) &>> 1
            if self[mid].timestamp < cutoff {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < n else { return [] }
        return slice(fromLogicalIndex: low)
    }

    /// Convenience overload accepting a `ChartTimeRange`.
    func suffix(for range: ChartTimeRange, relativeTo now: Date = Date()) -> [TimeSeriesPoint] {
        suffix(within: range.seconds, relativeTo: now)
    }
}

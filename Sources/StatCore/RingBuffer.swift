import Foundation

/// Fixed-capacity value-type ring buffer with O(1) push and zero-allocation traversal.
public struct RingBuffer<Element>: Sendable where Element: Sendable {
    public let capacity: Int
    private var storage: [Element]
    private var head: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int, repeating initial: Element) {
        let cap = max(1, capacity)
        self.capacity = cap
        self.storage = Array(repeating: initial, count: cap)
    }

    public mutating func push(_ value: Element) {
        storage[head] = value
        head = (head + 1) % capacity
        if count < capacity {
            count += 1
        }
    }

    public mutating func removeAll(repeating initial: Element) {
        for i in 0..<capacity {
            storage[i] = initial
        }
        head = 0
        count = 0
    }

    /// Index 0 is the oldest valid element; index `count - 1` is the newest.
    public subscript(index: Int) -> Element {
        precondition(index >= 0 && index < count, "RingBuffer index out of bounds")
        let start = (head - count + capacity) % capacity
        return storage[(start + index) % capacity]
    }

    public var latest: Element? {
        guard count > 0 else { return nil }
        return storage[(head - 1 + capacity) % capacity]
    }

    public func toArray() -> [Element] {
        guard count > 0 else { return [] }
        var result: [Element] = []
        result.reserveCapacity(count)
        let start = (head - count + capacity) % capacity
        for i in 0..<count {
            result.append(storage[(start + i) % capacity])
        }
        return result
    }
}

public extension RingBuffer where Element == Float {
    func stats() -> (min: Float, max: Float, mean: Float)? {
        guard count > 0 else { return nil }
        let start = (head - count + capacity) % capacity
        var minVal = storage[start]
        var maxVal = minVal
        var sum: Double = 0
        for i in 0..<count {
            let v = storage[(start + i) % capacity]
            if v < minVal { minVal = v }
            if v > maxVal { maxVal = v }
            sum += Double(v)
        }
        return (minVal, maxVal, Float(sum / Double(count)))
    }
}

import Foundation

/// Fixed-capacity scrollback addressed by absolute stream offset: keeps the newest `capacity` bytes, and
/// `endOffset` counts every byte ever appended (plus the starting offset), so clients can resume by offset.
/// Storage grows on demand up to `capacity` (a quiet or exited terminal holds only what it printed); while it is
/// short of capacity `head == 0` and `storage.count == count`.
struct ByteRing: Sendable {
    let capacity: Int
    private var storage: [UInt8]
    private var head = 0
    private(set) var count = 0
    private(set) var endOffset: UInt64

    init(capacity: Int, endOffset: UInt64 = 0) {
        precondition(capacity > 0, "capacity must be positive")
        self.capacity = capacity
        self.storage = []
        self.endOffset = endOffset
    }

    /// Bytes of backing storage in use (grows with `count` until the ring first fills).
    var allocatedBytes: Int { storage.count }

    var startOffset: UInt64 { endOffset - UInt64(count) }

    mutating func append(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        endOffset += UInt64(bytes.count)
        var slice = bytes[...]
        if count + slice.count <= capacity, storage.count == count {
            storage.append(contentsOf: slice)
            count += slice.count
            return
        }
        if storage.count < capacity { storage.append(contentsOf: repeatElement(0, count: capacity - storage.count)) }
        if slice.count > capacity {
            slice = slice.suffix(capacity)
            head = 0
            count = 0
        }
        let writeStart = (head + count) % capacity
        let firstRun = min(slice.count, capacity - writeStart)
        let secondRun = slice.count - firstRun
        storage.withUnsafeMutableBufferPointer { buffer in
            _ = slice.prefix(firstRun).copyBytes(to: UnsafeMutableBufferPointer(rebasing: buffer[writeStart ..< writeStart + firstRun]))
            if secondRun > 0 {
                _ = slice.dropFirst(firstRun).copyBytes(to: UnsafeMutableBufferPointer(rebasing: buffer[0 ..< secondRun]))
            }
        }
        let total = count + slice.count
        if total > capacity {
            head = (head + total - capacity) % capacity
            count = capacity
        } else {
            count = total
        }
    }

    /// The bytes from `offset` to the end. An offset older than `startOffset` is clamped up to it; one at or
    /// past `endOffset` yields no bytes and `start == endOffset`.
    func read(from offset: UInt64) -> (start: UInt64, data: Data) {
        let start = min(max(offset, startOffset), endOffset)
        let skip = Int(start - startOffset)
        let length = count - skip
        guard length > 0 else { return (start, Data()) }
        var out = Data(count: length)
        let from = (head + skip) % capacity
        let firstRun = min(length, capacity - from)
        out.withUnsafeMutableBytes { dest in
            storage.withUnsafeBytes { src in
                dest.baseAddress!.copyMemory(from: src.baseAddress! + from, byteCount: firstRun)
                if length > firstRun {
                    (dest.baseAddress! + firstRun).copyMemory(from: src.baseAddress!, byteCount: length - firstRun)
                }
            }
        }
        return (start, out)
    }
}

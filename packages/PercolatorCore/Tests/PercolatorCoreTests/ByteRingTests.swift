import Foundation
import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ByteRingTests {
    @Test func appendBelowCapacity() {
        var ring = ByteRing(capacity: 8)
        ring.append(Data([1, 2, 3]))
        #expect(ring.count == 3)
        #expect(ring.startOffset == 0)
        #expect(ring.endOffset == 3)
        let read = ring.read(from: 0)
        #expect(read.start == 0)
        #expect(read.data == Data([1, 2, 3]))
    }

    @Test func wrapAroundReadsInOrder() {
        var ring = ByteRing(capacity: 4)
        ring.append(Data([1, 2, 3]))
        ring.append(Data([4, 5, 6]))
        #expect(ring.startOffset == 2)
        #expect(ring.endOffset == 6)
        #expect(ring.read(from: 0).data == Data([3, 4, 5, 6]))
        #expect(ring.read(from: 4).data == Data([5, 6]))
    }

    @Test func exactlyCapacity() {
        var ring = ByteRing(capacity: 4)
        ring.append(Data([1, 2, 3, 4]))
        #expect(ring.count == 4)
        #expect(ring.read(from: 0).data == Data([1, 2, 3, 4]))
        ring.append(Data([5]))
        #expect(ring.read(from: 0) == (1, Data([2, 3, 4, 5])))
    }

    @Test func oversizedAppendKeepsNewest() {
        var ring = ByteRing(capacity: 4)
        ring.append(Data([9]))
        ring.append(Data([1, 2, 3, 4, 5, 6, 7]))
        #expect(ring.endOffset == 8)
        #expect(ring.startOffset == 4)
        #expect(ring.read(from: 0) == (4, Data([4, 5, 6, 7])))
    }

    @Test func staleOffsetClampsToStart() {
        var ring = ByteRing(capacity: 2)
        ring.append(Data([1, 2, 3]))
        let read = ring.read(from: 0)
        #expect(read.start == 1)
        #expect(read.data == Data([2, 3]))
    }

    @Test func readAtOrPastEndIsEmpty() {
        var ring = ByteRing(capacity: 4)
        ring.append(Data([1, 2]))
        #expect(ring.read(from: 2) == (2, Data()))
        #expect(ring.read(from: 50) == (2, Data()))
    }

    @Test func startingEndOffset() {
        var ring = ByteRing(capacity: 4, endOffset: 100)
        #expect(ring.startOffset == 100)
        ring.append(Data([1]))
        #expect(ring.read(from: 0) == (100, Data([1])))
    }

    @Test func storageGrowsWithUseAndStopsAtCapacity() {
        var ring = ByteRing(capacity: 1 << 20)
        #expect(ring.allocatedBytes == 0)
        ring.append(Data(repeating: 7, count: 100))
        #expect(ring.allocatedBytes == 100)
        ring.append(Data(repeating: 8, count: 1 << 21))
        #expect(ring.allocatedBytes == 1 << 20)
        #expect(ring.count == 1 << 20)
        ring.append(Data([9]))
        #expect(ring.allocatedBytes == 1 << 20)
        #expect(ring.read(from: 0).data.last == 9)
    }

    @Test func manySmallAppendsEqualModel() {
        var generator = SeededGenerator(seed: 42)
        for capacity in [1, 3, 16, 100] {
            var ring = ByteRing(capacity: capacity)
            var model: [UInt8] = []
            for _ in 0 ..< 300 {
                let size = Int.random(in: 0 ... 40, using: &generator)
                let chunk = (0 ..< size).map { _ in UInt8.random(in: 0 ... 255, using: &generator) }
                ring.append(Data(chunk))
                model += chunk
                let expected = Array(model.suffix(capacity))
                let read = ring.read(from: 0)
                #expect(Array(read.data) == expected)
                #expect(ring.endOffset == UInt64(model.count))
                #expect(read.start == UInt64(model.count - expected.count))
            }
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

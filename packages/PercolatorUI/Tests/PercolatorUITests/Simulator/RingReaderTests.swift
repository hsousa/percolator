import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct RingReaderTests {
    private func expectOpenFails(_ name: String, _ expected: RingReaderError, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: expected, sourceLocation: sourceLocation) { _ = try RingReader(name: name) }
    }

    @Test func aPublishedFrameReadsBackWithItsHeader() throws {
        let ring = try TestRing(width: 4, height: 2, epoch: 7, orientation: 90)
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        #expect(reader.latestStable() == nil, "nothing published yet")
        ring.publish(byte: 0xAB)
        let snapshot = try #require(reader.latestStable())
        #expect(snapshot.pixels == Data(repeating: 0xAB, count: 32))
        #expect(snapshot.header == RingReader.Header(width: 4, height: 2, bytesPerRow: 16, slotCount: 3, latest: 1,
                                                      orientationDegrees: 90, epoch: 7, frameCounter: 1))
        #expect(reader.header == snapshot.header)
        ring.heartbeat()
        #expect(reader.header.frameCounter == 2)
    }

    @Test func paddedRowsKeepTheRingsStride() throws {
        let ring = try TestRing(width: 3, height: 2, bytesPerRow: 16)
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        ring.publish(byte: 5)
        let snapshot = try #require(reader.latestStable())
        #expect(snapshot.header.bytesPerRow == 16)
        #expect(snapshot.pixels.count == 32)
    }

    @Test func aMissingNameIsNotFound() {
        expectOpenFails("/pcl-ui-0-deadbeef", .notFound)
    }

    @Test func aRingUnlinkedAfterOpenStillReads() throws {
        let ring = try TestRing()
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        ring.publish(byte: 3)
        ring.unlink()
        expectOpenFails(ring.name, .notFound)
        #expect(reader.latestStable()?.pixels == Data(repeating: 3, count: 32))
    }

    @Test func aRetiredRingIsStale() throws {
        let ring = try TestRing(epoch: 4)
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        #expect(!reader.isStale(against: 4))
        ring.retire(successorEpoch: 5)
        #expect(reader.isStale(against: 4))
        #expect(reader.header.epoch == 5)
        #expect(reader.header.frameCounter == 1)
    }

    @Test func aClosedReaderReadsNothingAndClosesTwice() throws {
        let ring = try TestRing()
        defer { ring.close() }
        ring.publish(byte: 1)
        let reader = try RingReader(name: ring.name)
        reader.close()
        reader.close()
        #expect(reader.latestStable() == nil)
        #expect(reader.header.width == 4)
    }

    @Test func garbageMagicIsRefused() throws {
        let ring = try TestRing(size: 4096)
        defer { ring.close() }
        ring.header(width: 2, height: 2, bytesPerRow: 8, magic: 0x1234_5678)
        expectOpenFails(ring.name, .badMagic)
    }

    @Test func anotherVersionIsRefused() throws {
        let ring = try TestRing(size: 4096)
        defer { ring.close() }
        ring.header(width: 2, height: 2, bytesPerRow: 8, version: 2)
        expectOpenFails(ring.name, .badVersion)
    }

    @Test func anObjectSmallerThanItsLayoutIsRefused() throws {
        let unsized = try TestRing(size: 0)
        defer { unsized.close() }
        expectOpenFails(unsized.name, .badSize)
        // One page, but the header claims 3 slots of 100x100 BGRA (120 kB).
        let short = try TestRing(size: 4096)
        defer { short.close() }
        short.header(width: 100, height: 100, bytesPerRow: 400)
        expectOpenFails(short.name, .badSize)
    }

    @Test func anObjectOverTheMappingCapIsRefused() throws {
        let huge = try TestRing(size: RingReader.maxMappedBytes + 4096)
        defer { huge.close() }
        huge.header(width: 2, height: 2, bytesPerRow: 8)
        expectOpenFails(huge.name, .badSize)
    }

    @Test func aHostileHeaderThrowsInsteadOfTrapping() throws {
        let ring = try TestRing(size: 4096)
        defer { ring.close() }
        let cases: [(width: Int, height: Int, bytesPerRow: Int, slots: Int)] = [
            (0, 2, 8, 3),                                            // zero width
            (2, 0, 8, 3),                                            // zero height
            (4, 2, 8, 3),                                            // rows shorter than width * 4
            (2, 2, 8, 4),                                            // slot count
            (1, 0xFFFF_FFFF, 0xFFFF_FFFF, 3),                        // bytesPerRow * height overflows
            (0x3FFF_FFFF, 0x7FFF_FFFF, 0xFFFF_FFFF, 3),              // * 3 slots overflows
            (0xFFFF_FFFF, 1, 0xFFFF_FFFF, 3),                        // width * 4 > bytesPerRow
        ]
        for item in cases {
            ring.header(width: item.width, height: item.height, bytesPerRow: item.bytesPerRow, slots: item.slots)
            #expect(throws: RingReaderError.self, "\(item)") { _ = try RingReader(name: ring.name) }
        }
        ring.header(width: 2, height: 2, bytesPerRow: 8)
        #expect(throws: Never.self) { try RingReader(name: ring.name).close() }
    }

    @Test func aSlotStuckMidWriteIsNeverReturned() throws {
        let ring = try TestRing(width: 2, height: 2, size: 4096)
        defer { ring.close() }
        ring.setSeq(3, slot: 0)  // slot 0 (= latest) odd: being written
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        #expect(reader.latestStable(maxAttempts: 5) == nil)
        ring.setSeq(4, slot: 0)
        #expect(reader.latestStable()?.pixels.count == 16)
        ring.put(7, at: SimulatorRingLayout.latestOffset)    // out of range latest
        #expect(reader.latestStable() == nil)
    }

    @Test func copyIntoADestinationHonoursItsStride() throws {
        let ring = try TestRing(width: 2, height: 2)
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        ring.publish(byte: 9)
        var buffer = [UInt8](repeating: 0, count: 2 * 12)
        let header = buffer.withUnsafeMutableBytes { raw in
            reader.copyLatestStable(into: raw.baseAddress!, bytesPerRow: 12, rows: 2)
        }
        #expect(header?.frameCounter == 1)
        #expect(buffer[0..<8].allSatisfy { $0 == 9 })
        #expect(buffer[8..<12].allSatisfy { $0 == 0 }, "destination padding untouched")
        #expect(buffer[12..<20].allSatisfy { $0 == 9 })
        // A destination too small for the ring is refused, not overrun.
        var small = [UInt8](repeating: 0, count: 8)
        let refused = small.withUnsafeMutableBytes { raw in
            reader.copyLatestStable(into: raw.baseAddress!, bytesPerRow: 4, rows: 2)
        }
        #expect(refused == nil)
    }

    /// A writer thread publishes frames each filled with one byte while the reader reads: every snapshot returned is
    /// one whole frame.
    @Test func readsUnderAConcurrentWriterAreNeverTorn() throws {
        let side = 32
        let ring = try TestRing(width: side, height: side)
        defer { ring.close() }
        let reader = try RingReader(name: ring.name)
        defer { reader.close() }
        let stop = StopSignal()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var counter = 0
            repeat {  // at least one frame, however late the thread starts
                ring.publish(byte: UInt8(truncatingIfNeeded: counter))
                counter += 1
            } while !stop.isSet
            done.signal()
        }
        for _ in 0..<2000 {
            guard let snapshot = reader.latestStable() else { continue }
            #expect(snapshot.pixels.count == side * side * 4)
            if !Self.isWhole(snapshot.pixels) {
                Issue.record("torn snapshot")
                break
            }
        }
        stop.set()
        done.wait()
        // A starved writer can be mid-write at every read above (none stable): only a torn read fails there. Once the
        // writer stopped, the latest frame reads whole (#338).
        let settled = try #require(reader.latestStable())
        #expect(settled.pixels.count == side * side * 4 && Self.isWhole(settled.pixels))
    }

    private static func isWhole(_ pixels: Data) -> Bool {
        guard let first = pixels.first else { return false }
        return pixels.allSatisfy { $0 == first }
    }
}

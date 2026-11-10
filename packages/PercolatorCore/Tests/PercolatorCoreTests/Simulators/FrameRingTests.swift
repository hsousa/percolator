import Darwin
import Foundation
import PercolatorProtocol
@testable import PercolatorSimWorkerKit
import Synchronization
import Testing
@testable import PercolatorCore

/// A hand-made shm object with a writable mapping, for hostile/garbage headers. `remove()` unmaps + unlinks.
final class CraftedRing {
    let name: String
    private let base: UnsafeMutableRawPointer?
    private let size: Int

    struct Failed: Error {}

    /// `size` 0 leaves the object unsized (fstat 0). The object is page-rounded by macOS.
    init(size: Int) throws {
        name = FrameRingWriter.makeName(pid: getpid())
        let fd = try SharedMemory.createExclusive(name: name)
        defer { close(fd) }
        self.size = size
        guard size > 0 else { base = nil; return }
        guard ftruncate(fd, off_t(size)) == 0,
              let mapped = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            shm_unlink(name)
            throw Failed()
        }
        base = mapped
    }

    func put(_ value: UInt32, at offset: Int) { base?.storeBytes(of: value, toByteOffset: offset, as: UInt32.self) }

    /// A well-formed v1 header for `width`×`height` (tight rows), nothing published.
    func header(width: Int, height: Int, bytesPerRow: Int? = nil, slots: Int = 3) {
        put(SimulatorRingLayout.magic, at: SimulatorRingLayout.magicOffset)
        put(SimulatorRingLayout.version, at: SimulatorRingLayout.versionOffset)
        put(UInt32(truncatingIfNeeded: width), at: SimulatorRingLayout.widthOffset)
        put(UInt32(truncatingIfNeeded: height), at: SimulatorRingLayout.heightOffset)
        put(UInt32(truncatingIfNeeded: bytesPerRow ?? width * 4), at: SimulatorRingLayout.bytesPerRowOffset)
        put(UInt32(slots), at: SimulatorRingLayout.slotCountOffset)
    }

    func remove() {
        if let base { munmap(base, size) }
        shm_unlink(name)
    }
}

final class StopFlag: Sendable {
    private let flag = Atomic<Bool>(false)
    var isSet: Bool { flag.load(ordering: .acquiring) }
    func set() { flag.store(true, ordering: .releasing) }
}

@Suite(.timeLimit(.minutes(1))) struct FrameRingTests {
    private func writer(width: Int = 4, height: Int = 2, orientation: Int = 0, epoch: UInt32 = 7) throws -> FrameRingWriter {
        try FrameRingWriter(name: FrameRingWriter.makeName(pid: getpid()), width: width, height: height, bytesPerRow: width * 4,
                            orientationDegrees: orientation, epoch: epoch, registry: RingRegistry())
    }

    private func frame(width: Int = 4, height: Int = 2, byte: UInt8) -> PercolatorSimWorkerKit.Frame {
        PercolatorSimWorkerKit.Frame(width: width, height: height, bytesPerRow: width * 4,
                                     pixels: Data(repeating: byte, count: width * 4 * height))
    }

    private func expectOpenFails(_ name: String, _ expected: FrameRingError, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: expected, sourceLocation: sourceLocation) { _ = try FrameRing(name: name) }
    }

    @Test func aPublishedFrameReadsBackWithItsHeader() throws {
        let ring = try writer(orientation: 90)
        defer { ring.close() }
        let reader = try FrameRing(name: ring.name)
        defer { reader.close() }
        #expect(reader.latestStable() == nil, "nothing published yet")
        #expect(ring.publish(frame(byte: 0xAB), orientationDegrees: 90))
        let snapshot = try #require(reader.latestStable())
        #expect(snapshot.pixels == Data(repeating: 0xAB, count: 32))
        #expect(snapshot.header == FrameRing.Header(width: 4, height: 2, bytesPerRow: 16, slotCount: 3, latest: 1,
                                                     orientationDegrees: 90, epoch: 7, frameCounter: 1))
        #expect(reader.header == snapshot.header)
        ring.heartbeat()
        #expect(reader.header.frameCounter == 2)
    }

    @Test func aMissingNameIsNotFound() {
        expectOpenFails("/percolator-sim-0-deadbeef", .notFound)
    }

    @Test func aRingUnlinkedAfterOpenStillReads() throws {
        let ring = try writer()
        let reader = try FrameRing(name: ring.name)
        defer { reader.close() }
        #expect(ring.publish(frame(byte: 3), orientationDegrees: 0))
        ring.close()
        expectOpenFails(ring.name, .notFound)
        #expect(reader.latestStable()?.pixels == Data(repeating: 3, count: 32))
    }

    @Test func aRetiredRingIsStale() throws {
        let ring = try writer(epoch: 4)
        let reader = try FrameRing(name: ring.name)
        defer { reader.close() }
        #expect(!reader.isStale(against: 4))
        ring.retire(successorEpoch: 5)
        #expect(reader.isStale(against: 4))
        #expect(reader.header.epoch == 5)
        #expect(reader.header.frameCounter == 1)
    }

    @Test func aClosedReaderReadsNothing() throws {
        let ring = try writer()
        defer { ring.close() }
        #expect(ring.publish(frame(byte: 1), orientationDegrees: 0))
        let reader = try FrameRing(name: ring.name)
        reader.close()
        reader.close()
        #expect(reader.latestStable() == nil)
        #expect(reader.header.width == 4)
    }

    @Test func garbageMagicIsRefused() throws {
        let crafted = try CraftedRing(size: 4096)
        defer { crafted.remove() }
        crafted.header(width: 2, height: 2)
        crafted.put(0x1234_5678, at: SimulatorRingLayout.magicOffset)
        expectOpenFails(crafted.name, .badMagic)
    }

    @Test func anotherVersionIsRefused() throws {
        let crafted = try CraftedRing(size: 4096)
        defer { crafted.remove() }
        crafted.header(width: 2, height: 2)
        crafted.put(2, at: SimulatorRingLayout.versionOffset)
        expectOpenFails(crafted.name, .badVersion)
    }

    @Test func anObjectSmallerThanItsLayoutIsRefused() throws {
        let unsized = try CraftedRing(size: 0)
        defer { unsized.remove() }
        expectOpenFails(unsized.name, .badSize)
        // One page, but the header claims 3 slots of 100x100 BGRA (120 kB).
        let short = try CraftedRing(size: 4096)
        defer { short.remove() }
        short.header(width: 100, height: 100)
        expectOpenFails(short.name, .badSize)
    }

    @Test func anObjectOverTheMappingCapIsRefused() throws {
        let huge = try CraftedRing(size: FrameRing.maxMappedBytes + 4096)
        defer { huge.remove() }
        huge.header(width: 2, height: 2)
        expectOpenFails(huge.name, .badSize)
    }

    @Test func aHostileHeaderThrowsInsteadOfTrapping() throws {
        let crafted = try CraftedRing(size: 4096)
        defer { crafted.remove() }
        let cases: [(width: Int, height: Int, bytesPerRow: Int, slots: Int)] = [
            (0, 2, 8, 3),                                            // zero width
            (2, 0, 8, 3),                                            // zero height
            (4, 2, 8, 3),                                            // rows shorter than width * 4
            (2, 2, 8, 4),                                            // slot count
            (1, 0xFFFF_FFFF, 0xFFFF_FFFF, 3),                        // bytesPerRow * height overflows
            (0x3FFF_FFFF, 0x7FFF_FFFF, 0xFFFF_FFFF, 3),              // * 3 slots overflows
        ]
        for item in cases {
            crafted.header(width: item.width, height: item.height, bytesPerRow: item.bytesPerRow, slots: item.slots)
            #expect(throws: FrameRingError.self, "\(item)") { _ = try FrameRing(name: crafted.name) }
        }
        crafted.header(width: 2, height: 2)
        #expect(throws: Never.self) { try FrameRing(name: crafted.name).close() }
    }

    @Test func aSlotStuckMidWriteIsNeverReturned() throws {
        let crafted = try CraftedRing(size: 4096)
        defer { crafted.remove() }
        crafted.header(width: 2, height: 2)
        crafted.put(3, at: SimulatorRingLayout.slotSeqOffset)  // slot 0 (= latest) odd: being written
        let reader = try FrameRing(name: crafted.name)
        defer { reader.close() }
        #expect(reader.latestStable(maxAttempts: 5) == nil)
        crafted.put(4, at: SimulatorRingLayout.slotSeqOffset)
        #expect(reader.latestStable()?.pixels.count == 16)
        crafted.put(7, at: SimulatorRingLayout.latestOffset)    // out of range latest
        #expect(reader.latestStable() == nil)
    }

    /// A writer thread publishes frames each filled with one byte (counter & 0xFF) while the reader reads: every
    /// snapshot returned is one whole frame.
    @Test func readsUnderAConcurrentWriterAreNeverTorn() throws {
        let side = 32
        let ring = try writer(width: side, height: side)
        defer { ring.close() }
        let reader = try FrameRing(name: ring.name)
        defer { reader.close() }
        let stop = StopFlag()
        let done = DispatchSemaphore(value: 0)
        let frames = (0..<256).map { frame(width: side, height: side, byte: UInt8($0)) }
        Thread.detachNewThread {
            var counter = 0
            repeat {  // at least one frame, however late the thread starts
                ring.publish(frames[counter & 0xFF], orientationDegrees: 0)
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

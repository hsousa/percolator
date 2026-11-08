import Darwin
import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// A read-only view of a ring, mapped by name like a reader process would.
struct RingProbe: ~Copyable {
    let base: UnsafeRawPointer
    let size: Int

    init(name: String) throws {
        let mapped = try SharedMemory.mapReadOnly(name: name)
        base = mapped.base
        size = mapped.size
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), size) }

    func u32(_ offset: Int) -> UInt32 { base.load(fromByteOffset: offset, as: UInt32.self) }
    func u64(_ offset: Int) -> UInt64 { base.load(fromByteOffset: offset, as: UInt64.self) }
    var latest: Int { Int(u32(RingConstants.latestOffset)) }
    var frameCounter: UInt64 { u64(RingConstants.frameCounterOffset) }
    func seq(_ slot: Int) -> UInt32 { u32(RingConstants.slotSeqOffset + slot * 4) }

    func slot(_ index: Int) -> Data {
        let width = Int(u32(RingConstants.bytesPerRowOffset)), height = Int(u32(RingConstants.heightOffset))
        let offset = RingConstants.slotOffset(index, bytesPerRow: width, height: height)
        return Data(bytes: base + offset, count: RingConstants.slotSize(bytesPerRow: width, height: height))
    }
}

/// Unique per test (tests run in parallel in one process).
func testRingName() -> String {
    "/pcl-t-\(getpid())-" + String(UInt32.random(in: 0...UInt32.max), radix: 16)
}

private func frame(width: Int = 4, height: Int = 2, fill: UInt8? = nil) -> Frame {
    let count = width * height * 4
    let pixels = Data((0..<count).map { fill ?? UInt8(truncatingIfNeeded: $0) })
    return Frame(width: width, height: height, bytesPerRow: width * 4, pixels: pixels)
}

private func writer(_ name: String, epoch: UInt32 = 7) throws -> FrameRingWriter {
    try FrameRingWriter(name: name, width: 4, height: 2, bytesPerRow: 16, orientationDegrees: 90, epoch: epoch,
                        registry: RingRegistry())
}

@Suite(.timeLimit(.minutes(1))) struct FrameRingWriterTests {
    @Test func initialisesTheHeader() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        let probe = try RingProbe(name: name)
        // macOS rounds a shm object's size up to the page size: readers check `>=`.
        #expect(probe.size >= RingConstants.totalSize(bytesPerRow: 16, height: 2))
        #expect(probe.size < RingConstants.totalSize(bytesPerRow: 16, height: 2) + Int(getpagesize()))
        #expect(probe.u32(RingConstants.magicOffset) == RingConstants.magic)
        #expect(probe.u32(RingConstants.versionOffset) == RingConstants.version)
        #expect(probe.u32(RingConstants.widthOffset) == 4)
        #expect(probe.u32(RingConstants.heightOffset) == 2)
        #expect(probe.u32(RingConstants.bytesPerRowOffset) == 16)
        #expect(probe.u32(RingConstants.slotCountOffset) == 3)
        #expect(probe.u32(RingConstants.orientationOffset) == 90)
        #expect(probe.u32(RingConstants.epochOffset) == 7)
        #expect(probe.frameCounter == 0)
        #expect((0..<3).allSatisfy { probe.seq($0) == 0 })
        #expect(ring.name == name)
    }

    @Test func isPrivateToTheUser() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        let fd = try SharedMemory.openReadOnly(name: name)
        defer { Darwin.close(fd) }
        var info = stat()
        #expect(fstat(fd, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    @Test func publishCopiesIntoASlotAndPublishesIt() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        let first = frame()
        #expect(ring.publish(first, orientationDegrees: 180))
        let probe = try RingProbe(name: name)
        #expect(probe.latest != 0)
        #expect(probe.slot(probe.latest) == first.pixels)
        #expect(probe.frameCounter == 1)
        #expect(probe.seq(probe.latest) == 2)
        #expect(probe.u32(RingConstants.orientationOffset) == 180)
    }

    @Test func neverWritesTheLatestSlotAndCyclesAllThree() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        let probe = try RingProbe(name: name)
        var seen: [Int] = []
        for index in 0..<6 {
            let before = probe.latest
            #expect(ring.publish(frame(fill: UInt8(index)), orientationDegrees: 0))
            #expect(probe.latest != before)
            #expect(probe.slot(probe.latest) == frame(fill: UInt8(index)).pixels)
            #expect(probe.seq(probe.latest) % 2 == 0)
            seen.append(probe.latest)
        }
        #expect(Set(seen.prefix(3)) == [0, 1, 2])
        #expect(probe.frameCounter == 6)
    }

    @Test func heartbeatBumpsTheCounterOnly() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        #expect(ring.publish(frame(fill: 3), orientationDegrees: 0))
        let probe = try RingProbe(name: name)
        let latest = probe.latest, seqs = (0..<3).map { probe.seq($0) }
        ring.heartbeat()
        ring.heartbeat()
        #expect(probe.frameCounter == 3)
        #expect(probe.latest == latest)
        #expect((0..<3).map { probe.seq($0) } == seqs)
    }

    @Test func rejectsAFrameOfAnotherSize() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        #expect(!ring.publish(frame(width: 2, height: 2), orientationDegrees: 0))
        #expect(!ring.publish(Frame(width: 4, height: 2, bytesPerRow: 16, pixels: Data(count: 31)), orientationDegrees: 0))
        let probe = try RingProbe(name: name)
        #expect(probe.frameCounter == 0)
        #expect((0..<3).allSatisfy { probe.seq($0) == 0 })
    }

    @Test func closeUnlinksAndIsIdempotent() throws {
        let name = testRingName()
        let ring = try writer(name)
        ring.close()
        #expect(throws: SharedMemoryError(call: "shm_open", code: ENOENT)) { try SharedMemory.openReadOnly(name: name) }
        ring.close()
        ring.heartbeat()
        #expect(!ring.publish(frame(), orientationDegrees: 0))
    }

    @Test func refusesAnExistingName() throws {
        let name = testRingName()
        let ring = try writer(name)
        defer { ring.close() }
        #expect(throws: SharedMemoryError(call: "shm_open", code: EEXIST)) { try writer(name) }
    }

    @Test func refusesABadGeometry() {
        #expect(throws: FrameError.self) {
            try FrameRingWriter(name: testRingName(), width: 4, height: 2, bytesPerRow: 15, orientationDegrees: 0, epoch: 1)
        }
        #expect(throws: FrameError.self) {
            try FrameRingWriter(name: testRingName(), width: 0, height: 2, bytesPerRow: 16, orientationDegrees: 0, epoch: 1)
        }
    }

    @Test func registryClosesEveryOpenRing() throws {
        let registry = RingRegistry()
        let names = [testRingName(), testRingName()]
        let rings = try names.map {
            try FrameRingWriter(name: $0, width: 4, height: 2, bytesPerRow: 16, orientationDegrees: 0, epoch: 1, registry: registry)
        }
        #expect(registry.count == 2)
        rings[0].close()
        #expect(registry.count == 1)
        registry.closeAll()
        #expect(registry.count == 0)
        for name in names {
            #expect(throws: SharedMemoryError(call: "shm_open", code: ENOENT)) { try SharedMemory.openReadOnly(name: name) }
        }
    }

    @Test func refusesASizeThatOverflows() {
        // bytesPerRow · height overflows Int: refused, never trapped.
        #expect(throws: FrameError.tooLarge) {
            try FrameRingWriter(name: testRingName(), width: 1, height: Int(UInt32.max), bytesPerRow: Int(UInt32.max),
                                orientationDegrees: 0, epoch: 1, registry: RingRegistry())
        }
        #expect(throws: FrameError.self) {
            try FrameRingWriter(name: testRingName(), width: Int.max, height: 2, bytesPerRow: 16, orientationDegrees: 0,
                                epoch: 1, registry: RingRegistry())
        }
        #expect(RingConstants.checkedTotalSize(bytesPerRow: Int(UInt32.max), height: Int(UInt32.max)) == nil)
        #expect(RingConstants.checkedTotalSize(bytesPerRow: 16, height: 2) == RingConstants.totalSize(bytesPerRow: 16, height: 2))
    }

    @Test func reportsItsOrientation() throws {
        let ring = try writer(testRingName())
        defer { ring.close() }
        #expect(ring.orientationDegrees == 90)
        #expect(ring.publish(frame(), orientationDegrees: 270))
        #expect(ring.orientationDegrees == 270)
    }

    @Test func matchesLatestComparesWithThePublishedSlot() throws {
        let ring = try writer(testRingName())
        defer { ring.close() }
        // Nothing published yet: never a match (the zero-filled slot is not a frame).
        #expect(!ring.matchesLatest(frame(fill: 0)))
        #expect(ring.publish(frame(fill: 4), orientationDegrees: 0))
        #expect(ring.matchesLatest(frame(fill: 4)))
        var oneByteOff = frame(fill: 4)
        oneByteOff.pixels[31] = 5
        #expect(!ring.matchesLatest(oneByteOff))
        #expect(!ring.matchesLatest(frame(width: 2, height: 2, fill: 4)))
        ring.close()
        #expect(!ring.matchesLatest(frame(fill: 4)))
    }

    @Test func retireStampsTheSuccessorEpochThenUnlinks() throws {
        let name = testRingName()
        let registry = RingRegistry()
        let ring = try FrameRingWriter(name: name, width: 4, height: 2, bytesPerRow: 16, orientationDegrees: 0, epoch: 3,
                                       registry: registry)
        #expect(ring.publish(frame(fill: 1), orientationDegrees: 0))
        // A reader that mapped the ring before keeps its mapping and sees the change.
        let probe = try RingProbe(name: name)
        ring.retire(successorEpoch: 4)
        #expect(probe.u32(RingConstants.epochOffset) == 4)
        #expect(probe.frameCounter == 2)
        #expect(throws: SharedMemoryError(call: "shm_open", code: ENOENT)) { try SharedMemory.openReadOnly(name: name) }
        #expect(registry.count == 0)
        ring.retire(successorEpoch: 9)
        #expect(probe.u32(RingConstants.epochOffset) == 4)
    }

    @Test func workerExitCleanUpUnlinksEveryRing() throws {
        let rings = RingRegistry()
        let name = testRingName()
        _ = try FrameRingWriter(name: name, width: 4, height: 2, bytesPerRow: 16, orientationDegrees: 0, epoch: 1,
                                registry: rings)
        WorkerExit.cleanUp(ChildRegistry(), rings: rings)
        #expect(rings.count == 0)
        #expect(throws: SharedMemoryError(call: "shm_open", code: ENOENT)) { try SharedMemory.openReadOnly(name: name) }
    }

    @Test(arguments: [Int32(1), 4_242, 99_999])
    func namesFitTheShmLimit(pid: Int32) {
        let name = FrameRingWriter.makeName(pid: pid)
        #expect(name.utf8.count <= 31)
        #expect(name.hasPrefix("/percolator-sim-\(pid)-"))
        let suffix = name.dropFirst("/percolator-sim-\(pid)-".count)
        #expect(suffix.count == 8)
        let hex = suffix.allSatisfy { $0.isHexDigit }
        #expect(hex)
        #expect(FrameRingWriter.makeName(pid: pid) != name)
    }
}

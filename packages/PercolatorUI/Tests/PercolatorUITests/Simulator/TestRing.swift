import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

/// A writable POSIX shm ring in the `SimulatorRingLayout` format for reader/renderer tests (the UI test target can't
/// import the worker kit's `FrameRingWriter`). Same seqlock as the writer: seq odd → release fence → copy → seq even
/// (release) → latest (release) → frameCounter +1 (release). `size` lets a test craft short/huge objects; `header`
/// rewrites raw header fields for hostile cases. `unlink()` removes the name (mapping kept), `close()` unmaps too.
final class TestRing: @unchecked Sendable {
    struct Failed: Error {}

    let name: String
    let width: Int
    let height: Int
    let bytesPerRow: Int
    private let base: UnsafeMutableRawPointer?
    private let size: Int
    private let lock = NSLock()
    private var closed = false

    private typealias Create = @convention(c) (UnsafePointer<CChar>, CInt, CInt) -> CInt
    private static let create: Create? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__shm_open")
        .map { unsafeBitCast($0, to: Create.self) }

    /// A well-formed ring (tight rows unless `bytesPerRow`), nothing published. `size` nil = the layout's total size;
    /// 0 = an unsized object (no mapping, no header).
    init(width: Int = 4, height: Int = 2, bytesPerRow: Int? = nil, epoch: UInt32 = 1, orientation: UInt32 = 0,
         size: Int? = nil, name: String = TestRing.makeName()) throws {
        let rowBytes = bytesPerRow ?? width * 4
        self.name = name
        self.width = width
        self.height = height
        self.bytesPerRow = rowBytes
        let objectSize = size ?? SimulatorRingLayout.totalSize(bytesPerRow: rowBytes, height: height)
        self.size = objectSize
        guard let create = Self.create else { throw Failed() }
        let fd = create(name, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard fd >= 0 else { throw Failed() }
        defer { Darwin.close(fd) }
        guard objectSize > 0 else { base = nil; return }
        guard ftruncate(fd, off_t(objectSize)) == 0,
              let mapped = mmap(nil, objectSize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            shm_unlink(name)
            throw Failed()
        }
        base = mapped
        header(width: width, height: height, bytesPerRow: rowBytes)
        (mapped + SimulatorRingLayout.latestOffset).bindMemory(to: Atomic<UInt32>.self, capacity: 3)
        (mapped + SimulatorRingLayout.frameCounterOffset).bindMemory(to: Atomic<UInt64>.self, capacity: 1)
        (mapped + SimulatorRingLayout.slotSeqOffset).bindMemory(to: Atomic<UInt32>.self, capacity: SimulatorRingLayout.slotCount)
        u32(SimulatorRingLayout.epochOffset)?.pointee.store(epoch, ordering: .releasing)
        u32(SimulatorRingLayout.orientationOffset)?.pointee.store(orientation, ordering: .releasing)
    }

    deinit { close() }

    /// ≤ 31 bytes (PSHMNAMLEN).
    static func makeName() -> String {
        "/pcl-ui-\(getpid())-" + String(UInt32.random(in: 0...UInt32.max), radix: 16)
    }

    /// Raw (non-atomic) header write for magic/version/geometry fields.
    func put(_ value: UInt32, at offset: Int) { base?.storeBytes(of: value, toByteOffset: offset, as: UInt32.self) }

    func header(width: Int, height: Int, bytesPerRow: Int, slots: Int = SimulatorRingLayout.slotCount,
                magic: UInt32 = SimulatorRingLayout.magic, version: UInt32 = SimulatorRingLayout.version) {
        put(magic, at: SimulatorRingLayout.magicOffset)
        put(version, at: SimulatorRingLayout.versionOffset)
        put(UInt32(truncatingIfNeeded: width), at: SimulatorRingLayout.widthOffset)
        put(UInt32(truncatingIfNeeded: height), at: SimulatorRingLayout.heightOffset)
        put(UInt32(truncatingIfNeeded: bytesPerRow), at: SimulatorRingLayout.bytesPerRowOffset)
        put(UInt32(slots), at: SimulatorRingLayout.slotCountOffset)
    }

    /// Publishes a frame whose every byte is `byte`.
    func publish(byte: UInt8, orientation: UInt32? = nil) {
        lock.withLock {
            guard let base, !closed, let latest = u32(SimulatorRingLayout.latestOffset) else { return }
            let slot = (Int(latest.pointee.load(ordering: .relaxed)) + 1) % SimulatorRingLayout.slotCount
            guard let seq = u32(SimulatorRingLayout.slotSeqOffset + slot * 4) else { return }
            let start = seq.pointee.load(ordering: .relaxed)
            seq.pointee.store(start &+ 1, ordering: .relaxed)
            atomicMemoryFence(ordering: .releasing)
            let slotSize = bytesPerRow * height
            memset(base + SimulatorRingLayout.slotOffset(slot, bytesPerRow: bytesPerRow, height: height), Int32(byte), slotSize)
            seq.pointee.store(start &+ 2, ordering: .releasing)
            if let orientation { u32(SimulatorRingLayout.orientationOffset)?.pointee.store(orientation, ordering: .relaxed) }
            latest.pointee.store(UInt32(slot), ordering: .releasing)
            _ = counter?.pointee.wrappingAdd(1, ordering: .releasing)
        }
    }

    func heartbeat() { lock.withLock { _ = counter?.pointee.wrappingAdd(1, ordering: .releasing) } }

    /// Sets a slot's seq directly (odd = stuck mid-write) and points `latest` at it.
    func setSeq(_ value: UInt32, slot: Int) {
        u32(SimulatorRingLayout.slotSeqOffset + slot * 4)?.pointee.store(value, ordering: .releasing)
        u32(SimulatorRingLayout.latestOffset)?.pointee.store(UInt32(slot), ordering: .releasing)
        _ = counter?.pointee.wrappingAdd(1, ordering: .releasing)
    }

    /// What the worker does on a resize: successor epoch stamped, counter bumped, name unlinked (mapping kept here).
    func retire(successorEpoch: UInt32) {
        u32(SimulatorRingLayout.epochOffset)?.pointee.store(successorEpoch, ordering: .releasing)
        _ = counter?.pointee.wrappingAdd(1, ordering: .releasing)
        unlink()
    }

    func unlink() { shm_unlink(name) }

    func close() {
        let unmap: Bool = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        guard unmap else { return }
        if let base { munmap(base, size) }
        shm_unlink(name)
    }

    private var counter: UnsafeMutablePointer<Atomic<UInt64>>? {
        base.map { ($0 + SimulatorRingLayout.frameCounterOffset).assumingMemoryBound(to: Atomic<UInt64>.self) }
    }

    private func u32(_ offset: Int) -> UnsafeMutablePointer<Atomic<UInt32>>? {
        base.map { ($0 + offset).assumingMemoryBound(to: Atomic<UInt32>.self) }
    }
}

final class StopSignal: Sendable {
    private let flag = Atomic<Bool>(false)
    var isSet: Bool { flag.load(ordering: .acquiring) }
    func set() { flag.store(true, ordering: .releasing) }
}

/// Polls `condition` every 10 ms until it holds. No wall-clock deadline: the full suite keeps the main actor busy, so a
/// condition that only needs main-actor turns must not fail because a loaded run was slow (#452). The test's
/// `.timeLimit` bounds it: once the task is cancelled it returns the condition's last answer. Never use it to assert that
/// something does NOT happen.
@MainActor func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    while true {
        if condition() { return true }
        do { try await Task.sleep(for: .milliseconds(10)) } catch { return condition() }
    }
}

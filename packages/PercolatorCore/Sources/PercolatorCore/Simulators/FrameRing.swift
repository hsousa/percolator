import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

enum FrameRingError: Error, Equatable {
    /// No shared-memory object by that name (never created, or already unlinked).
    case notFound
    case badMagic
    case badVersion
    /// The object is smaller than its header + slots, or larger than `FrameRing.maxMappedBytes`.
    case badSize
    /// width/height/bytesPerRow/slotCount inconsistent or overflowing.
    case badGeometry
    case system(call: String, code: Int32)
}

/// Read-only mapping of a worker's shared-memory frame ring (`SimulatorRingLayout`; writer = the kit's
/// `FrameRingWriter`). Geometry is validated once at open (the writer never changes it: a new size = a new ring with a
/// new name and epoch). Seqlock reads: `latest` (acquire) → slot seq (acquire, even and ≥ 2 = published) → copy →
/// acquire fence → seq unchanged. A retired ring (the worker resized) carries its successor's epoch in its header:
/// `isStale(against:)` reports it, and the caller re-reads the ring via attach/`ringStart`. Stays valid after the name
/// is unlinked (the mapping keeps the object alive) until `close()`.
final class FrameRing: @unchecked Sendable {
    struct Header: Equatable {
        var width: Int
        var height: Int
        var bytesPerRow: Int
        var slotCount: Int
        var latest: Int
        var orientationDegrees: Int
        var epoch: UInt32
        var frameCounter: UInt64
    }

    /// An owned copy of one stable slot (`bytesPerRow * height` bytes, BGRA).
    struct Snapshot {
        let header: Header
        let pixels: Data
    }

    /// Larger objects are refused before mapping (a hostile or corrupt size never maps gigabytes).
    static let maxMappedBytes = 256 << 20

    let name: String
    private let lock = NSLock()
    private var base: UnsafeRawPointer?
    private let size: Int
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int
    private let slotSize: Int

    init(name: String) throws {
        self.name = name
        let fd = try ReadOnlySharedMemory.open(name: name)
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw FrameRingError.system(call: "fstat", code: errno) }
        let objectSize = Int(info.st_size)
        // macOS rounds the object up to a page: only a lower bound on the layout's size, never equality.
        guard objectSize >= SimulatorRingLayout.headerSize, objectSize <= Self.maxMappedBytes else { throw FrameRingError.badSize }
        guard let mapped = mmap(nil, objectSize, PROT_READ, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            throw FrameRingError.system(call: "mmap", code: errno)
        }
        let raw = UnsafeRawPointer(mapped)
        do {
            let geometry = try Self.validate(raw, size: objectSize)
            width = geometry.width
            height = geometry.height
            bytesPerRow = geometry.bytesPerRow
            slotSize = geometry.slotSize
        } catch {
            munmap(mapped, objectSize)
            throw error
        }
        // The fields the writer races on are only ever read as atomics (the writer binds the same ranges).
        (raw + SimulatorRingLayout.latestOffset).bindMemory(to: Atomic<UInt32>.self, capacity: 3)
        (raw + SimulatorRingLayout.frameCounterOffset).bindMemory(to: Atomic<UInt64>.self, capacity: 1)
        (raw + SimulatorRingLayout.slotSeqOffset).bindMemory(to: Atomic<UInt32>.self, capacity: SimulatorRingLayout.slotCount)
        size = objectSize
        base = raw
    }

    deinit { close() }

    /// Current header (dynamic fields re-read). After `close()`: geometry only, the rest zero.
    var header: Header {
        lock.withLock {
            guard let base else {
                return Header(width: width, height: height, bytesPerRow: bytesPerRow, slotCount: SimulatorRingLayout.slotCount,
                              latest: 0, orientationDegrees: 0, epoch: 0, frameCounter: 0)
            }
            return readHeader(base, latest: Int(Self.u32(base, SimulatorRingLayout.latestOffset).pointee.load(ordering: .acquiring)))
        }
    }

    /// True when the header's epoch differs from `epoch` (the ring this caller attached to): the worker replaced it.
    func isStale(against epoch: UInt32) -> Bool { header.epoch != epoch }

    /// The latest published slot, copied; nil before the first publish, when closed, or when every attempt raced the
    /// writer (seq odd or changed during the copy).
    func latestStable(maxAttempts: Int = 3) -> Snapshot? {
        lock.withLock {
            guard let base else { return nil }
            for _ in 0..<max(1, maxAttempts) {
                let latest = Int(Self.u32(base, SimulatorRingLayout.latestOffset).pointee.load(ordering: .acquiring))
                guard latest < SimulatorRingLayout.slotCount else { return nil }
                let seq = Self.u32(base, SimulatorRingLayout.slotSeqOffset + latest * 4)
                let before = seq.pointee.load(ordering: .acquiring)
                // Odd = being written; 0 = never written (fresh ring).
                guard before & 1 == 0, before >= 2 else { continue }
                let header = readHeader(base, latest: latest)
                let offset = SimulatorRingLayout.headerSize + latest * slotSize
                let pixels = Data(bytes: base + offset, count: slotSize)
                // Orders the copy's loads before the re-check (pairs with the writer's release fence after seq odd).
                atomicMemoryFence(ordering: .acquiring)
                if seq.pointee.load(ordering: .relaxed) == before { return Snapshot(header: header, pixels: pixels) }
            }
            return nil
        }
    }

    /// munmap; idempotent. Never unlinks (the worker and the daemon's service own the name).
    func close() {
        lock.withLock {
            guard let base else { return }
            munmap(UnsafeMutableRawPointer(mutating: base), size)
            self.base = nil
        }
    }

    private func readHeader(_ base: UnsafeRawPointer, latest: Int) -> Header {
        Header(
            width: width, height: height, bytesPerRow: bytesPerRow, slotCount: SimulatorRingLayout.slotCount, latest: latest,
            orientationDegrees: Int(Self.u32(base, SimulatorRingLayout.orientationOffset).pointee.load(ordering: .relaxed)),
            epoch: Self.u32(base, SimulatorRingLayout.epochOffset).pointee.load(ordering: .acquiring),
            frameCounter: (base + SimulatorRingLayout.frameCounterOffset).assumingMemoryBound(to: Atomic<UInt64>.self)
                .pointee.load(ordering: .acquiring)
        )
    }

    private struct Geometry {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let slotSize: Int
    }

    /// Magic, version, then geometry with overflow-checked sizes (the Protocol's `totalSize` is unchecked).
    private static func validate(_ base: UnsafeRawPointer, size: Int) throws -> Geometry {
        func field(_ offset: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        guard UInt32(field(SimulatorRingLayout.magicOffset)) == SimulatorRingLayout.magic else { throw FrameRingError.badMagic }
        guard UInt32(field(SimulatorRingLayout.versionOffset)) == SimulatorRingLayout.version else { throw FrameRingError.badVersion }
        let width = field(SimulatorRingLayout.widthOffset)
        let height = field(SimulatorRingLayout.heightOffset)
        let bytesPerRow = field(SimulatorRingLayout.bytesPerRowOffset)
        guard width > 0, height > 0, field(SimulatorRingLayout.slotCountOffset) == SimulatorRingLayout.slotCount else {
            throw FrameRingError.badGeometry
        }
        let row = width.multipliedReportingOverflow(by: 4)
        guard !row.overflow, bytesPerRow >= row.partialValue else { throw FrameRingError.badGeometry }
        let slot = bytesPerRow.multipliedReportingOverflow(by: height)
        let slots = slot.partialValue.multipliedReportingOverflow(by: SimulatorRingLayout.slotCount)
        let total = slots.partialValue.addingReportingOverflow(SimulatorRingLayout.headerSize)
        guard !slot.overflow, !slots.overflow, !total.overflow else { throw FrameRingError.badGeometry }
        guard size >= total.partialValue else { throw FrameRingError.badSize }
        return Geometry(width: width, height: height, bytesPerRow: bytesPerRow, slotSize: slot.partialValue)
    }

    // Offsets are 4/8-aligned and the mapping page-aligned; `Atomic` has its value's layout.
    private static func u32(_ base: UnsafeRawPointer, _ offset: Int) -> UnsafePointer<Atomic<UInt32>> {
        (base + offset).assumingMemoryBound(to: Atomic<UInt32>.self)
    }
}

/// `shm_open` is variadic (unavailable in Swift). Opening an existing object needs no mode, so the 2-argument form is
/// called through `dlsym` (no variadic argument passed: ABI-safe). Duplicates the kit's `SharedMemory.openReadOnly`
/// (Core may not import the kit). Readers never create.
enum ReadOnlySharedMemory {
    private typealias Open = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
    private static let openFunction: Open? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open")
        .map { unsafeBitCast($0, to: Open.self) }

    static func open(name: String) throws -> Int32 {
        guard let openFunction else { throw FrameRingError.system(call: "shm_open", code: ENOSYS) }
        let fd = openFunction(name, O_RDONLY)
        guard fd >= 0 else {
            let code = errno
            throw code == ENOENT ? FrameRingError.notFound : FrameRingError.system(call: "shm_open", code: code)
        }
        return fd
    }
}

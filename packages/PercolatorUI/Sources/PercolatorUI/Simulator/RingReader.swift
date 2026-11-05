import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

public enum RingReaderError: Error, Equatable {
    /// No shared-memory object by that name (never created, or already unlinked).
    case notFound
    case badMagic
    case badVersion
    /// Smaller than its header + slots, or larger than `RingReader.maxMappedBytes`.
    case badSize
    /// width/height/bytesPerRow/slotCount inconsistent or overflowing.
    case badGeometry
    case system(call: String, code: Int32)
}

/// Read-only mapping of a simulator worker's shm frame ring (`SimulatorRingLayout`), the app's copy of Core's
/// `FrameRing` (UI can't import Core; same contract, keep both in step). Geometry validated once at open, overflow
/// checked; the object may be page-rounded, so `size >= total`, never `==`. Seqlock reads with `Atomic` bound over the
/// mapping like the writer. A retired ring carries its successor's epoch (`isStale(against:)`). Stays readable after
/// the name is unlinked until `close()`.
public final class RingReader: @unchecked Sendable {
    public struct Header: Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var bytesPerRow: Int
        public var slotCount: Int
        public var latest: Int
        public var orientationDegrees: Int
        public var epoch: UInt32
        public var frameCounter: UInt64
    }

    /// An owned copy of one stable slot (`bytesPerRow * height` bytes, BGRA).
    public struct Snapshot: Equatable, Sendable {
        public let header: Header
        public let pixels: Data
    }

    /// Larger objects are refused before mapping.
    public static let maxMappedBytes = 256 << 20

    public let name: String
    private let lock = NSLock()
    private var base: UnsafeRawPointer?
    private let size: Int
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int
    private let slotSize: Int

    public init(name: String) throws {
        self.name = name
        let fd = try ReadOnlySharedMemory.open(name: name)
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw RingReaderError.system(call: "fstat", code: errno) }
        let objectSize = Int(info.st_size)
        guard objectSize >= SimulatorRingLayout.headerSize, objectSize <= Self.maxMappedBytes else { throw RingReaderError.badSize }
        guard let mapped = mmap(nil, objectSize, PROT_READ, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            throw RingReaderError.system(call: "mmap", code: errno)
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
        (raw + SimulatorRingLayout.latestOffset).bindMemory(to: Atomic<UInt32>.self, capacity: 3)
        (raw + SimulatorRingLayout.frameCounterOffset).bindMemory(to: Atomic<UInt64>.self, capacity: 1)
        (raw + SimulatorRingLayout.slotSeqOffset).bindMemory(to: Atomic<UInt32>.self, capacity: SimulatorRingLayout.slotCount)
        size = objectSize
        base = raw
    }

    deinit { close() }

    /// Current header (dynamic fields re-read). After `close()`: geometry only, the rest zero.
    public var header: Header {
        lock.withLock {
            guard let base else {
                return Header(width: width, height: height, bytesPerRow: bytesPerRow, slotCount: SimulatorRingLayout.slotCount,
                              latest: 0, orientationDegrees: 0, epoch: 0, frameCounter: 0)
            }
            return readHeader(base, latest: Int(Self.u32(base, SimulatorRingLayout.latestOffset).pointee.load(ordering: .acquiring)))
        }
    }

    /// True when the header's epoch differs from `epoch` (the one this reader attached to): the worker replaced it.
    public func isStale(against epoch: UInt32) -> Bool { header.epoch != epoch }

    /// The latest published slot, copied; nil before the first publish, when closed, or when every attempt raced the
    /// writer.
    public func latestStable(maxAttempts: Int = 3) -> Snapshot? {
        var pixels = Data(count: slotSize)
        let header = pixels.withUnsafeMutableBytes { raw -> Header? in
            guard let destination = raw.baseAddress else { return nil }
            return copyLatestStable(into: destination, bytesPerRow: bytesPerRow, rows: height, maxAttempts: maxAttempts)
        }
        return header.map { Snapshot(header: $0, pixels: pixels) }
    }

    /// Copies the latest stable slot row by row into `destination` (`rows` rows of `bytesPerRow`, which must hold the
    /// ring's rows: else nil, nothing written). Returns the slot's header, or nil (destination contents then undefined:
    /// a torn copy is never reported as a frame).
    public func copyLatestStable(into destination: UnsafeMutableRawPointer, bytesPerRow destinationBytesPerRow: Int,
                                 rows: Int, maxAttempts: Int = 3) -> Header? {
        let rowBytes = width * 4
        guard rows >= height, destinationBytesPerRow >= rowBytes else { return nil }
        return lock.withLock {
            guard let base else { return nil }
            for _ in 0..<max(1, maxAttempts) {
                let latest = Int(Self.u32(base, SimulatorRingLayout.latestOffset).pointee.load(ordering: .acquiring))
                guard latest < SimulatorRingLayout.slotCount else { return nil }
                let seq = Self.u32(base, SimulatorRingLayout.slotSeqOffset + latest * 4)
                let before = seq.pointee.load(ordering: .acquiring)
                // Odd = being written; 0 = never written.
                guard before & 1 == 0, before >= 2 else { continue }
                let header = readHeader(base, latest: latest)
                let slot = base + SimulatorRingLayout.headerSize + latest * slotSize
                if destinationBytesPerRow == bytesPerRow {
                    destination.copyMemory(from: slot, byteCount: slotSize)
                } else {
                    for row in 0..<height {
                        (destination + row * destinationBytesPerRow).copyMemory(from: slot + row * bytesPerRow, byteCount: rowBytes)
                    }
                }
                // Orders the copy's loads before the re-check (pairs with the writer's release fence after seq odd).
                atomicMemoryFence(ordering: .acquiring)
                if seq.pointee.load(ordering: .relaxed) == before { return header }
            }
            return nil
        }
    }

    /// munmap; idempotent. Never unlinks (the worker and the daemon own the name).
    public func close() {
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

    private static func validate(_ base: UnsafeRawPointer, size: Int) throws -> Geometry {
        func field(_ offset: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        guard UInt32(field(SimulatorRingLayout.magicOffset)) == SimulatorRingLayout.magic else { throw RingReaderError.badMagic }
        guard UInt32(field(SimulatorRingLayout.versionOffset)) == SimulatorRingLayout.version else { throw RingReaderError.badVersion }
        let width = field(SimulatorRingLayout.widthOffset)
        let height = field(SimulatorRingLayout.heightOffset)
        let bytesPerRow = field(SimulatorRingLayout.bytesPerRowOffset)
        guard width > 0, height > 0, field(SimulatorRingLayout.slotCountOffset) == SimulatorRingLayout.slotCount else {
            throw RingReaderError.badGeometry
        }
        let row = width.multipliedReportingOverflow(by: 4)
        guard !row.overflow, bytesPerRow >= row.partialValue else { throw RingReaderError.badGeometry }
        let slot = bytesPerRow.multipliedReportingOverflow(by: height)
        let slots = slot.partialValue.multipliedReportingOverflow(by: SimulatorRingLayout.slotCount)
        let total = slots.partialValue.addingReportingOverflow(SimulatorRingLayout.headerSize)
        guard !slot.overflow, !slots.overflow, !total.overflow else { throw RingReaderError.badGeometry }
        guard size >= total.partialValue else { throw RingReaderError.badSize }
        return Geometry(width: width, height: height, bytesPerRow: bytesPerRow, slotSize: slot.partialValue)
    }

    // Offsets are 4/8-aligned and the mapping page-aligned; `Atomic` has its value's layout.
    private static func u32(_ base: UnsafeRawPointer, _ offset: Int) -> UnsafePointer<Atomic<UInt32>> {
        (base + offset).assumingMemoryBound(to: Atomic<UInt32>.self)
    }
}

/// `shm_open` is variadic (unavailable in Swift): the 2-argument form through `dlsym` (no variadic argument passed:
/// ABI-safe). Duplicates Core's `ReadOnlySharedMemory`. Readers never create.
enum ReadOnlySharedMemory {
    private typealias Open = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
    private static let openFunction: Open? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open")
        .map { unsafeBitCast($0, to: Open.self) }

    static func open(name: String) throws -> Int32 {
        guard let openFunction else { throw RingReaderError.system(call: "shm_open", code: ENOSYS) }
        let fd = openFunction(name, O_RDONLY)
        guard fd >= 0 else {
            let code = errno
            throw code == ENOENT ? RingReaderError.notFound : RingReaderError.system(call: "shm_open", code: code)
        }
        return fd
    }
}

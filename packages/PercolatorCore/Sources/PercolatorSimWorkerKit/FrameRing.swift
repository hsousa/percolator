import Darwin
import Foundation
import Synchronization

/// The shared-memory frame ring layout, duplicated from Protocol's `SimulatorRingLayout` (the kit may not import it);
/// `RingLayoutCompatibilityTests` (Core tests) pins every value. Header (64 bytes, u32 little endian unless noted):
/// magic, version, width, height, bytesPerRow, slotCount, latest, orientation (degrees), epoch, frameCounter (u64 at
/// 40), slot seqs (u32 × 3 at 48); then `slotCount` slots of `bytesPerRow * height` bytes.
public enum RingConstants {
    /// "PCLR"
    public static let magic: UInt32 = 0x5043_4C52
    public static let version: UInt32 = 1
    public static let headerSize = 64
    public static let slotCount = 3
    public static let magicOffset = 0
    public static let versionOffset = 4
    public static let widthOffset = 8
    public static let heightOffset = 12
    public static let bytesPerRowOffset = 16
    public static let slotCountOffset = 20
    public static let latestOffset = 24
    public static let orientationOffset = 28
    public static let epochOffset = 32
    public static let frameCounterOffset = 40
    public static let slotSeqOffset = 48
    public static func slotSize(bytesPerRow: Int, height: Int) -> Int { bytesPerRow * height }
    public static func slotOffset(_ index: Int, bytesPerRow: Int, height: Int) -> Int {
        headerSize + index * slotSize(bytesPerRow: bytesPerRow, height: height)
    }
    public static func totalSize(bytesPerRow: Int, height: Int) -> Int {
        headerSize + slotCount * slotSize(bytesPerRow: bytesPerRow, height: height)
    }
    /// `totalSize`, nil when it overflows `Int` (the writer refuses such a ring with `FrameError.tooLarge`).
    public static func checkedTotalSize(bytesPerRow: Int, height: Int) -> Int? {
        let slot = bytesPerRow.multipliedReportingOverflow(by: height)
        let slots = slot.partialValue.multipliedReportingOverflow(by: slotCount)
        let total = slots.partialValue.addingReportingOverflow(headerSize)
        guard !slot.overflow, !slots.overflow, !total.overflow else { return nil }
        return total.partialValue
    }
}

public struct SharedMemoryError: Error, Equatable, CustomStringConvertible {
    public var call: String
    public var code: Int32
    public var description: String { "\(call): \(String(cString: strerror(code)))" }
}

/// POSIX shared memory without a C target. `shm_open` is variadic (unavailable in Swift): creating calls libsystem's
/// non-variadic `__shm_open(name, oflag, mode)` (the stub `shm_open` forwards to; on x86_64 they are the same
/// symbol), opening an existing object calls `shm_open` with two arguments (no variadic argument passed: ABI-safe).
/// `__shm_open` stays confined to the writer (`createExclusive`); readers only ever use the 2-argument open.
enum SharedMemory {
    /// `mode` is the C `int` the variadic `shm_open` promotes its `mode_t` to (and `__shm_open` takes): `CInt`.
    private typealias Create = @convention(c) (UnsafePointer<CChar>, CInt, CInt) -> CInt
    private typealias Open = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
    private static let create: Create? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__shm_open").map { unsafeBitCast($0, to: Create.self) }
    private static let open: Open? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open").map { unsafeBitCast($0, to: Open.self) }

    /// `O_CREAT | O_EXCL | O_RDWR`, mode 0600.
    static func createExclusive(name: String) throws -> Int32 {
        guard let create else { throw SharedMemoryError(call: "shm_open", code: ENOSYS) }
        let fd = create(name, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard fd >= 0 else { throw SharedMemoryError(call: "shm_open", code: errno) }
        return fd
    }

    static func openReadOnly(name: String) throws -> Int32 {
        guard let open else { throw SharedMemoryError(call: "shm_open", code: ENOSYS) }
        let fd = open(name, O_RDONLY)
        guard fd >= 0 else { throw SharedMemoryError(call: "shm_open", code: errno) }
        return fd
    }

    /// Maps the whole object read-only (size from `fstat`); the caller munmaps.
    static func mapReadOnly(name: String) throws -> (base: UnsafeRawPointer, size: Int) {
        let fd = try openReadOnly(name: name)
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SharedMemoryError(call: "fstat", code: errno) }
        let size = Int(info.st_size)
        guard let base = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            throw SharedMemoryError(call: "mmap", code: errno)
        }
        return (UnsafeRawPointer(base), size)
    }
}

/// Every ring this process has open; `WorkerExit` unlinks them all on SIGTERM and stdin EOF (an unlinked name never
/// outlives the worker unless it is SIGKILLed: the daemon also unlinks by name).
public final class RingRegistry: @unchecked Sendable {
    public static let shared = RingRegistry()
    private let lock = NSLock()
    private var rings: [ObjectIdentifier: FrameRingWriter] = [:]

    public init() {}

    var count: Int { lock.withLock { rings.count } }

    func add(_ ring: FrameRingWriter) { lock.withLock { rings[ObjectIdentifier(ring)] = ring } }
    func remove(_ ring: FrameRingWriter) { lock.withLock { _ = rings.removeValue(forKey: ObjectIdentifier(ring)) } }

    public func closeAll() {
        let open = lock.withLock { Array(rings.values) }
        for ring in open { ring.close() }
    }
}

/// Writes frames into a named POSIX shared-memory ring (`RingConstants`) that readers in other processes map
/// read-only. Seqlock per slot: seq odd → copy → seq even (release); then `latest` (release) and `frameCounter`
/// (+1, release). The slot `latest` points at is never written (next slot index). All calls serialised by a lock.
public final class FrameRingWriter: @unchecked Sendable {
    public let name: String
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let epoch: UInt32
    private let size: Int
    private let lock = NSLock()
    private var base: UnsafeMutableRawPointer?
    /// Something was published (the latest slot holds a frame): `matchesLatest` compares only then.
    private var published = false
    private weak var registry: RingRegistry?

    /// `shm_open(O_CREAT|O_EXCL, 0600)`, `ftruncate` to `RingConstants.totalSize`, `mmap`, header written. The ring
    /// stays linked until `close()` (or the registry's `closeAll`).
    public init(
        name: String, width: Int, height: Int, bytesPerRow: Int, orientationDegrees: Int, epoch: UInt32,
        registry: RingRegistry = .shared
    ) throws {
        guard width > 0, height > 0 else { throw FrameError.zeroSize }
        let rowBytes = width.multipliedReportingOverflow(by: FramePacker.bytesPerPixel)
        guard !rowBytes.overflow, bytesPerRow >= rowBytes.partialValue, bytesPerRow <= Int(UInt32.max),
              height <= Int(UInt32.max) else { throw FrameError.badStride }
        guard let size = RingConstants.checkedTotalSize(bytesPerRow: bytesPerRow, height: height) else {
            throw FrameError.tooLarge
        }
        self.name = name
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.epoch = epoch
        self.size = size
        let fd = try SharedMemory.createExclusive(name: name)
        defer { Darwin.close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else {
            let code = errno
            shm_unlink(name)
            throw SharedMemoryError(call: "ftruncate", code: code)
        }
        guard let mapped = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            let code = errno
            shm_unlink(name)
            throw SharedMemoryError(call: "mmap", code: code)
        }
        base = mapped
        // Fresh object = zero filled: latest 0, frameCounter 0 (nothing published), every seq 0.
        mapped.storeBytes(of: RingConstants.magic, toByteOffset: RingConstants.magicOffset, as: UInt32.self)
        mapped.storeBytes(of: RingConstants.version, toByteOffset: RingConstants.versionOffset, as: UInt32.self)
        mapped.storeBytes(of: UInt32(width), toByteOffset: RingConstants.widthOffset, as: UInt32.self)
        mapped.storeBytes(of: UInt32(height), toByteOffset: RingConstants.heightOffset, as: UInt32.self)
        mapped.storeBytes(of: UInt32(bytesPerRow), toByteOffset: RingConstants.bytesPerRowOffset, as: UInt32.self)
        mapped.storeBytes(of: UInt32(RingConstants.slotCount), toByteOffset: RingConstants.slotCountOffset, as: UInt32.self)
        // The fields readers race on are only ever touched as atomics: latest + orientation + epoch (rewritten by
        // `retire`), frameCounter, seqs. Epoch sits right after orientation: one contiguous run of three u32s.
        (mapped + RingConstants.latestOffset).bindMemory(to: Atomic<UInt32>.self, capacity: 3)
        (mapped + RingConstants.frameCounterOffset).bindMemory(to: Atomic<UInt64>.self, capacity: 1)
        (mapped + RingConstants.slotSeqOffset).bindMemory(to: Atomic<UInt32>.self, capacity: RingConstants.slotCount)
        Self.u32(mapped, RingConstants.epochOffset).pointee.store(epoch, ordering: .releasing)
        Self.u32(mapped, RingConstants.orientationOffset).pointee.store(Self.degrees(orientationDegrees), ordering: .releasing)
        self.registry = registry
        registry.add(self)
    }

    deinit { close() }

    /// Copies `frame` into the next slot and publishes it. False (nothing written) when the frame's geometry differs
    /// from the ring's or the ring is closed.
    @discardableResult
    public func publish(_ frame: Frame, orientationDegrees: Int) -> Bool {
        let slotSize = RingConstants.slotSize(bytesPerRow: bytesPerRow, height: height)
        guard frame.width == width, frame.height == height, frame.bytesPerRow == bytesPerRow,
              frame.pixels.count >= slotSize else { return false }
        return lock.withLock {
            guard let base else { return false }
            let latest = Self.u32(base, RingConstants.latestOffset)
            let slot = (Int(latest.pointee.load(ordering: .relaxed)) + 1) % RingConstants.slotCount
            let seq = Self.u32(base, RingConstants.slotSeqOffset + slot * 4)
            let start = seq.pointee.load(ordering: .relaxed)
            seq.pointee.store(start &+ 1, ordering: .relaxed)
            // Orders the odd seq before the pixel stores (a reader that sees new pixels sees the odd seq).
            atomicMemoryFence(ordering: .releasing)
            let destination = base + RingConstants.slotOffset(slot, bytesPerRow: bytesPerRow, height: height)
            frame.pixels.withUnsafeBytes { source in
                if let pixels = source.baseAddress { destination.copyMemory(from: pixels, byteCount: slotSize) }
            }
            seq.pointee.store(start &+ 2, ordering: .releasing)
            Self.u32(base, RingConstants.orientationOffset).pointee.store(Self.degrees(orientationDegrees), ordering: .relaxed)
            latest.pointee.store(UInt32(slot), ordering: .releasing)
            _ = Self.counter(base).pointee.wrappingAdd(1, ordering: .releasing)
            published = true
            return true
        }
    }

    /// The header's orientation (degrees, 0…359): the one source of truth for the `ringStart` reply.
    public var orientationDegrees: Int {
        lock.withLock {
            guard let base else { return 0 }
            return Int(Self.u32(base, RingConstants.orientationOffset).pointee.load(ordering: .relaxed))
        }
    }

    /// True when `frame` has the ring's geometry and its pixels equal the latest published slot byte for byte
    /// (`memcmp`: a false match is impossible). False before the first publish and once closed. The writer is the
    /// only one writing the slots and never rewrites the latest one, so reading it here is race free.
    public func matchesLatest(_ frame: Frame) -> Bool {
        let slotSize = RingConstants.slotSize(bytesPerRow: bytesPerRow, height: height)
        guard frame.width == width, frame.height == height, frame.bytesPerRow == bytesPerRow,
              frame.pixels.count >= slotSize else { return false }
        return lock.withLock {
            guard let base, published else { return false }
            let latest = Int(Self.u32(base, RingConstants.latestOffset).pointee.load(ordering: .relaxed))
            let slot = base + RingConstants.slotOffset(latest, bytesPerRow: bytesPerRow, height: height)
            return frame.pixels.withUnsafeBytes { source in
                guard let pixels = source.baseAddress else { return false }
                return memcmp(slot, pixels, slotSize) == 0
            }
        }
    }

    /// `frameCounter += 1` without a copy: readers see a live, static screen.
    public func heartbeat() {
        lock.withLock {
            guard let base else { return }
            _ = Self.counter(base).pointee.wrappingAdd(1, ordering: .releasing)
        }
    }

    /// A successor ring replaced this one (size change): stamps `successorEpoch` into this header's epoch (release)
    /// and bumps `frameCounter` (a reader polling only the counter wakes and re-checks the epoch), then closes (unlink:
    /// readers that mapped it keep their mapping and see the stamp). No-op once closed.
    public func retire(successorEpoch: UInt32) {
        close { base in
            Self.u32(base, RingConstants.epochOffset).pointee.store(successorEpoch, ordering: .releasing)
            _ = Self.counter(base).pointee.wrappingAdd(1, ordering: .releasing)
        }
    }

    /// munmap + shm_unlink; idempotent. Readers that already mapped the ring keep their mapping.
    public func close() { close { _ in } }

    private func close(_ last: (UnsafeMutableRawPointer) -> Void) {
        let closed: Bool = lock.withLock {
            guard let base else { return false }
            last(base)
            munmap(base, size)
            shm_unlink(name)
            self.base = nil
            return true
        }
        if closed { registry?.remove(self) }
    }

    /// "/percolator-sim-<pid>-<8 hex>": at most 31 bytes (macOS `PSHMNAMLEN`) for pids up to 99999 (`PID_MAX`).
    public static func makeName(pid: Int32) -> String {
        let random = String(UInt32.random(in: 0...UInt32.max), radix: 16)
        return "/percolator-sim-\(pid)-" + String(repeating: "0", count: 8 - random.count) + random
    }

    private static func degrees(_ value: Int) -> UInt32 { UInt32(((value % 360) + 360) % 360) }

    // The offsets are 4/8-aligned and the mapping is page-aligned; `Atomic` has its value's layout.
    private static func u32(_ base: UnsafeMutableRawPointer, _ offset: Int) -> UnsafeMutablePointer<Atomic<UInt32>> {
        (base + offset).assumingMemoryBound(to: Atomic<UInt32>.self)
    }

    private static func counter(_ base: UnsafeMutableRawPointer) -> UnsafeMutablePointer<Atomic<UInt64>> {
        (base + RingConstants.frameCounterOffset).assumingMemoryBound(to: Atomic<UInt64>.self)
    }
}

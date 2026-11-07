import Foundation

/// One tightly packed BGRA frame (`bytesPerRow == width * 4`, `pixels.count == height * bytesPerRow`).
public struct Frame: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int
    public var pixels: Data

    public init(width: Int, height: Int, bytesPerRow: Int, pixels: Data) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.pixels = pixels
    }
}

public enum FrameError: Error, Equatable, CustomStringConvertible {
    case zeroSize
    case badStride
    case shortData(expected: Int, actual: Int)
    case timedOut
    case busy
    case tooLarge
    case unsupportedFormat(UInt32)
    /// The private API or the device's display is not reachable; the text says which.
    case unavailable(String)

    public var description: String {
        switch self {
        case .zeroSize: "frame has zero size"
        case .badStride: "frame row stride narrower than its width"
        case let .shortData(expected, actual): "frame data short: \(actual) of \(expected) bytes"
        case .timedOut: "frame timed out"
        case .busy: "framebuffer busy"
        case .tooLarge: "frame too large"
        case .unsupportedFormat(let format): "unsupported pixel format \(String(format: "%08x", format))"
        case .unavailable(let why): "framebuffer unavailable: \(why)"
        }
    }
}

/// Strips row padding from a strided 32-bit surface into tightly packed BGRA.
public enum FramePacker {
    public static let bytesPerPixel = 4

    /// Packs `bytes` (`height` rows of `bytesPerRow`) into `buffer`, which is resized and reused (one allocation per
    /// size, not per frame). The returned frame shares `buffer`'s storage (copy-on-write).
    public static func pack(
        width: Int, height: Int, bytesPerRow: Int, bytes: UnsafeRawBufferPointer, into buffer: inout Data
    ) throws -> Frame {
        guard width > 0, height > 0 else { throw FrameError.zeroSize }
        let (tight, overflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
        guard !overflow, bytesPerRow >= tight else { throw FrameError.badStride }
        let (needed, tooBig) = height.multipliedReportingOverflow(by: bytesPerRow)
        guard !tooBig, bytes.count >= needed, let base = bytes.baseAddress else {
            throw FrameError.shortData(expected: tooBig ? Int.max : needed, actual: bytes.count)
        }
        let total = tight * height
        if buffer.count != total { buffer.count = total }
        buffer.withUnsafeMutableBytes { out in
            guard let dst = out.baseAddress else { return }
            if bytesPerRow == tight {
                dst.copyMemory(from: base, byteCount: total)
            } else {
                for row in 0..<height {
                    (dst + row * tight).copyMemory(from: base + row * bytesPerRow, byteCount: tight)
                }
            }
        }
        return Frame(width: width, height: height, bytesPerRow: tight, pixels: buffer)
    }

    public static func pack(width: Int, height: Int, bytesPerRow: Int, data: Data) throws -> Frame {
        var buffer = Data()
        return try data.withUnsafeBytes { try pack(width: width, height: height, bytesPerRow: bytesPerRow, bytes: $0, into: &buffer) }
    }
}

/// Produces frames of one simulator's main display. Implementations bound their own waits by `timeout` and throw
/// `FrameError.timedOut`, and honour task cancellation.
public protocol FrameSource: Sendable {
    func nextFrame(timeout: Duration) async throws -> Frame
    /// Wake-up on screen change (the display's damage callbacks, one long-lived registration), nil = none: the ring
    /// pump polls instead. Only valid after a first `nextFrame` (the live source registers while capturing).
    var damage: (any DamageSignal)? { get }
    /// The pump is done with this source: drop the damage registration (idempotent, never blocks).
    func stopDamage()
    /// The ring pump will use `damage`: call before the first `nextFrame`, which then registers it. Never called for
    /// the `frame` op's source (no consumer: a callback per guest redraw for nothing).
    func enableDamage()
}

extension FrameSource {
    public var damage: (any DamageSignal)? { nil }
    public func stopDamage() {}
    public func enableDamage() {}
}

/// Edge-triggered "the screen was redrawn" signal, one consumer (the ring pump). Damage that arrives while nobody waits
/// is remembered (one flag: bursts coalesce).
public protocol DamageSignal: Sendable {
    /// Waits for damage (consumes it) or `timeout`: true = damage, false = timed out. Throws on cancellation.
    func next(timeout: Duration) async throws -> Bool
    /// Damage arrived that no `next` consumed yet (does not consume it).
    func pendingDamage() -> Bool
    /// Raw damage events so far (every callback, before coalescing): the guest's own redraw rate (`ringStats`).
    var eventCount: Int { get }
}

extension DamageSignal {
    public var eventCount: Int { 0 }
}

/// The live `DamageSignal`: `fire()` is called from CoreSimulator's callback thread, `next` suspends (never blocks the
/// cooperative pool). Every hand-off happens under one lock: a fire either resumes the current waiter (claiming it, so
/// its timeout/cancel can no longer win) or sets `pending`; a waiter consumes `pending` under the same lock. So damage
/// is never lost (not to a timeout race, not after a hand-off) and never delivered twice.
final class DamageLatch: DamageSignal, @unchecked Sendable {
    /// One `next` call. Lock-guarded by the latch; `result` holds an outcome decided before the continuation existed.
    private final class Wait: @unchecked Sendable {
        var continuation: CheckedContinuation<Bool, any Error>?
        var result: Result<Bool, any Error>?
        var finished = false
    }

    private let lock = NSLock()
    private var pending = false
    private var waiter: Wait?
    private var events = 0

    var eventCount: Int { lock.withLock { events } }

    func fire() {
        let resume: CheckedContinuation<Bool, any Error>? = lock.withLock {
            events += 1
            guard let wait = waiter else {
                pending = true
                return nil
            }
            waiter = nil
            return claim(wait, .success(true))
        }
        resume?.resume(returning: true)
    }

    func next(timeout: Duration) async throws -> Bool {
        try Task.checkCancellation()
        if lock.withLock({ () -> Bool in defer { pending = false }; return pending }) { return true }
        let wait = Wait()
        lock.withLock { waiter = wait }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finish(wait, .success(false))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let decided: Result<Bool, any Error>? = lock.withLock {
                    guard wait.finished else {
                        wait.continuation = continuation
                        return nil
                    }
                    return wait.result
                }
                if let decided { continuation.resume(with: decided) }
            }
        } onCancel: {
            finish(wait, .failure(CancellationError()))
        }
    }

    func pendingDamage() -> Bool { lock.withLock { pending } }

    var hasWaiter: Bool { lock.withLock { waiter != nil } }

    /// Timeout or cancellation: only if no fire claimed the wait first.
    private func finish(_ wait: Wait, _ result: Result<Bool, any Error>) {
        let resume: CheckedContinuation<Bool, any Error>? = lock.withLock {
            guard !wait.finished else { return nil }
            if waiter === wait { waiter = nil }
            return claim(wait, result)
        }
        resume?.resume(with: result)
    }

    /// Under `lock`: marks the wait finished; returns its continuation to resume outside the lock (nil = not installed
    /// yet: the stored `result` is delivered when it is).
    private func claim(_ wait: Wait, _ result: Result<Bool, any Error>) -> CheckedContinuation<Bool, any Error>? {
        wait.finished = true
        wait.result = result
        defer { wait.continuation = nil }
        return wait.continuation
    }
}

/// Decides the `framebuffer` capability and makes the source for a device.
public protocol FrameSourceProvider: Sendable {
    /// The capability probe: true only when every class/selector the source needs resolves.
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    /// Throws `FrameError.unavailable` when the device or its display cannot be reached (not cached: retried).
    func makeSource(udid: String, developerDir: String) async throws -> any FrameSource
}

/// The `frame` op: `{timeoutMs?}` → `{width, height, bytesPerRow, format: "BGRA", data: <base64>}`.
public enum FrameOp {
    public static let defaultTimeout: Duration = .seconds(5)
    public static let maxTimeoutMs = 30_000
    /// Largest raw frame whose base64 (4 chars per 3 bytes, `/` unescaped) plus the reply envelope fits one line
    /// under `WorkerLoop.maxLineBytes` (~24 MiB). Larger frames are refused, never sent as an oversized line.
    public static let maxRawBytes = (WorkerLoop.maxLineBytes - 4096) / 4 * 3

    static func timeout(_ args: [String: String]) -> Duration? {
        guard let text = args["timeoutMs"] else { return defaultTimeout }
        guard let millis = Int(text), (1...maxTimeoutMs).contains(millis) else { return nil }
        return .milliseconds(millis)
    }

    static func result(_ frame: Frame) -> [String: String] {
        [
            "width": String(frame.width), "height": String(frame.height), "bytesPerRow": String(frame.bytesPerRow),
            "format": "BGRA", "data": frame.pixels.base64EncodedString(),
        ]
    }
}

/// One cached source per udid (a worker drives one device); failed makes are not cached.
private actor FrameSourceCache {
    private var cached: (udid: String, source: any FrameSource)?

    func source(udid: String, make: () async throws -> any FrameSource) async throws -> any FrameSource {
        if let cached, cached.udid == udid { return cached.source }
        let source = try await make()
        cached = (udid, source)
        return source
    }
}

extension WorkerOpTable {
    /// Registers `frame` and the `framebuffer` capability probe.
    public func withFramebuffer(_ provider: some FrameSourceProvider) -> WorkerOpTable {
        let cache = FrameSourceCache()
        let developerDir = self.developerDir
        let loader = self.loader
        return registering("frame") { request in
            guard let timeout = FrameOp.timeout(request.args) else { return .failure(request.id, "invalid timeoutMs") }
            guard provider.isAvailable(loader()) else { return .failure(request.id, "framebuffer unavailable") }
            do {
                let source = try await cache.source(udid: request.udid) {
                    try await provider.makeSource(udid: request.udid, developerDir: developerDir.value)
                }
                let frame = try await source.nextFrame(timeout: timeout)
                guard frame.pixels.count <= FrameOp.maxRawBytes else { return .failure(request.id, "frame too large") }
                return .success(request.id, FrameOp.result(frame))
            } catch let error as FrameError {
                return .failure(request.id, error.description)
            } catch is CancellationError {
                return .failure(request.id, "cancelled")
            } catch {
                return .failure(request.id, "\(error)")
            }
        }
        .probing(CapabilityProbe(name: "framebuffer") { provider.isAvailable($0) })
    }
}

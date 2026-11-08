import Foundation

/// The unsolicited `pose` line: `{"event":"pose","degrees":N,"screen":"cover|inner","angle":A}`, no `id`. Same JSON as the
/// daemon's `SimWorkerEvent`; duplicated here because this library must not import Core (`WorkerWireCompatibilityTests`
/// pins the two together). `degrees` = what the picture shows (the `fold` reply's rule), `angle` the hinge (3 decimals).
public struct WorkerPoseEvent: Encodable, Sendable, Equatable {
    public var event: String
    public var degrees: Int
    public var screen: String
    public var angle: Double

    public init(degrees: Int, screen: String, angle: Double) {
        self.event = "pose"
        self.degrees = degrees
        self.screen = screen
        self.angle = angle
    }
}

/// The one writer of the NDJSON channel: reply lines (`WorkerLoop`) and event lines (`FoldState`'s sink, any thread) go
/// through one lock, so two lines never interleave. A failed write is logged once; later writes are skipped.
public final class ReplyWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var failed = false

    public init(_ handle: FileHandle, log: @escaping @Sendable (String) -> Void = WorkerLoop.logToStandardError) {
        self.handle = handle
        self.log = log
    }

    /// False once the channel can no longer be written (the loop then returns).
    @discardableResult
    public func write(_ reply: WorkerReply) -> Bool {
        // Encoded outside the lock, one encoder per call (a ~32 MiB frame must not block a pose emit).
        // Cannot fail: `WorkerReply` holds only Int, Bool, String and [String: String].
        guard let encoded = try? WorkerLoop.makeEncoder().encode(reply) else { return true }
        return writeLine(encoded)
    }

    public func emit(_ event: WorkerPoseEvent) {
        guard let encoded = try? WorkerLoop.makeEncoder().encode(event) else { return }
        writeLine(encoded)
    }

    @discardableResult
    private func writeLine(_ encoded: Data) -> Bool {
        lock.withLock {
            guard !failed else { return false }
            do {
                try handle.write(contentsOf: encoded + Data([0x0A]))
                return true
            } catch {
                failed = true
                log("stdout closed: \(error)")
                return false
            }
        }
    }
}

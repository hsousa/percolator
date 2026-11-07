import Darwin
import Foundation

/// Moves a foldable's hinge: smoothstep events from `from` to `to` over `ms`. The live one is `GuestHingeSender`; tests fake it.
public protocol HingeSending: Sendable {
    /// Returns once the last angle (always `to`) was transmitted; throws `HingeError` (or `CancellationError`).
    func sweep(udid: String, from: Double, to: Double, ms: Int) async throws
    /// Rotates a foldable's guest to `orientation` (one vendor event): the app adapts, the screens report the new orientation.
    func setOrientation(udid: String, _ orientation: DeviceOrientation) async throws
}

/// A readable reason a hinge send failed (the `fold` op replies `hinge send failed: <description>`).
public struct HingeError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The timing of a sweep, apart from the transport: steps from `FoldEasing` (one per ~33 ms), step `i` sent at its
/// `delayMs` after the start (absolute deadlines: send time never accumulates), cancellation checked before each.
struct HingeSweeper: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }

    func run(from: Double, to: Double, ms: Int, send: (Double) async throws -> Void) async throws {
        let start = now()
        for step in FoldEasing.steps(from: from, to: to, ms: ms) {
            try Task.checkCancellation()
            if step.delayMs > 0 { try await sleepUntil(start + .milliseconds(step.delayMs)) }
            try await send(step.angle)
        }
    }
}

/// The live hinge: vendor-defined HID events (`HingeWire`) to the guest dtuhidd through one cached `GuestHIDLink` per
/// device, reopened when broken. Every CoreSimulator / XPC call runs on one private serial queue (never the cooperative
/// pool); each send is bounded by `sendLimit` (a hung call wedges the queue: the sweep fails, later ones fail the same way).
public final class GuestHingeSender: HingeSending, @unchecked Sendable {
    /// The most one event is waited for (device lookup + link open + transmit + barrier).
    public static let sendLimit: Duration = .seconds(5)

    private let developerDir: @Sendable () -> String
    private let queue = DispatchQueue(label: "percolator-sim-worker.hinge")
    // Confined to `queue`.
    private var devices: [String: AnyObject] = [:]
    private var links: [String: GuestHIDLink] = [:]

    public init(developerDir: @escaping @Sendable () -> String = DeveloperDirectory.shared) {
        self.developerDir = developerDir
    }

    public func sweep(udid: String, from: Double, to: Double, ms: Int) async throws {
        guard UUID(uuidString: udid) != nil else { throw HingeError("invalid udid") }
        guard XPCBridge.shared != nil else { throw HingeError("no libxpc simulator bridge") }
        try await HingeSweeper().run(from: from, to: to, ms: ms) { angle in
            try await self.send(HingeWire.message(angle: angle), udid: udid)
        }
    }

    public func setOrientation(udid: String, _ orientation: DeviceOrientation) async throws {
        guard UUID(uuidString: udid) != nil else { throw HingeError("invalid udid") }
        guard XPCBridge.shared != nil else { throw HingeError("no libxpc simulator bridge") }
        try await send(HingeWire.orientationMessage(orientation), udid: udid)
    }

    private func send(_ message: XPCValue, udid: String) async throws {
        let outcome = await onQueue(limit: Self.sendLimit) { self.transmit(message, udid: udid) }
        guard let outcome else { throw HingeError("timed out") }
        if let failure = outcome { throw HingeError(failure) }
    }

    /// Runs `work` on the serial queue; nil once `limit` passes first (the work keeps its place on the queue).
    private func onQueue<Value: Sendable>(limit: Duration, _ work: @escaping @Sendable () -> Value) async -> Value? {
        let gate = OnceGate()
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        return await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            queue.async {
                let value = autoreleasepool(invoking: work)
                if gate.claim() { continuation.resume(returning: value) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if gate.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    /// Queue-confined. nil = transmitted, else why not.
    private func transmit(_ message: XPCValue, udid: String) -> String? {
        do throws(HingeError) {
            let link = try openLink(udid: udid)
            do {
                try link.transmit(message)
            } catch {
                links[udid] = nil
                throw HingeError(Self.why(error))
            }
            return nil
        } catch {
            return error.description
        }
    }

    private func openLink(udid: String) throws(HingeError) -> GuestHIDLink {
        let device = try bootedDevice(udid: udid)
        if let link = links[udid], !link.isBroken { return link }
        do {
            let link = try GuestHIDLink.open(on: device, feature: HingeWire.featureIdentifier)
            links[udid] = link
            return link
        } catch {
            throw HingeError(Self.why(error))
        }
    }

    private func bootedDevice(udid: String) throws(HingeError) -> AnyObject {
        let device: AnyObject
        if let known = devices[udid] {
            device = known
        } else {
            do {
                device = try SimDisplayAPI.device(udid: udid, developerDir: developerDir())
            } catch {
                throw HingeError(error.why)
            }
            devices[udid] = device
        }
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else {
            links[udid] = nil
            throw HingeError("device not booted")
        }
        return device
    }

    private static func why(_ error: HIDError) -> String {
        switch error {
        case .unavailable(let why), .sendFailed(let why): why
        case .timedOut: "timed out"
        }
    }
}

import CoreGraphics
import Foundation

/// How long a caller waits for each kind of event before it gets "hid timed out" (the event is then abandoned, see
/// `HIDTicket`). The wait starts when the event is handed to the transport, not while it waits for its turn.
public struct HIDDeadlines: Sendable, Equatable {
    public var touch: Duration
    public var button: Duration
    public var rotate: Duration
    /// A `text` op gets `text + keystroke × strokes`.
    public var text: Duration
    public var keystroke: Duration

    public init(touch: Duration, button: Duration, rotate: Duration, text: Duration = .seconds(5),
                keystroke: Duration = .milliseconds(25)) {
        self.touch = touch
        self.button = button
        self.rotate = rotate
        self.text = text
        self.keystroke = keystroke
    }

    /// A button press is two sends each followed by a barrier wait (up to 2 s each) plus the 50 ms hold, so it gets
    /// more than one touch event's 3 s. A rotation is one mach send bounded by a 2 s send timeout. Text: 2–4 sends per
    /// stroke, each with its barrier (live: ~1 ms each); 1000 strokes → 30 s.
    public static let standard = HIDDeadlines(touch: .seconds(3), button: .seconds(8), rotate: .seconds(3))

    public func timeout(for event: HIDEvent) -> Duration {
        switch event {
        case .touch, .screenTouch: touch
        case .button: button
        case .orientation: rotate
        case .keys(let strokes): text + keystroke * strokes.count
        }
    }
}

/// Per-worker HID state and ordering.
///
/// Ops take turns (FIFO in arrival order): each one finishes, fails, times out or is cancelled before the next is
/// handed to the transport, so pipelined down/move/up reach the device in order and a rotation's target and every
/// later touch's mapping are computed from the orientation the previous op left. The tracked orientation starts
/// portrait (CoreSimulator exposes no cheap read of it; a rotation made elsewhere, e.g. Simulator.app, is not seen) and
/// changes only after a successful send; `orientationSet` re-applies an absolute value.
///
/// Abandonment: a timed-out or cancelled event is dropped if the transport has not started it, except an `up`/`cancel`
/// owed for a delivered `down` (always sent). A `down` that did not succeed is followed at once by a best-effort `up`
/// sent only if that `down` was in fact delivered; a `down` while a touch is still held lifts the held one first.
/// A delivered `down` and where it went: move/up/cancel reuse its point's screen (`target`) and `orientation`.
struct HeldTouch {
    let ticket: HIDTicket
    let x: Double
    let y: Double
    let target: UInt64
    let orientation: DeviceOrientation
}

actor HIDController {
    private let provider: any HIDTransportProvider
    private let developerDir: LazyString
    private let deadlines: HIDDeadlines
    private let tracked: OrientationCell
    private let fold: FoldState
    private var cached: (udid: String, transport: any HIDTransport)?
    /// The last `down` (portrait point) no `up` has followed yet.
    private var held: HeldTouch?
    private var turnTaken = false
    private var line: [CheckedContinuation<Void, Never>] = []

    init(provider: any HIDTransportProvider, developerDir: LazyString, deadlines: HIDDeadlines,
         tracked: OrientationCell = OrientationCell(), fold: FoldState = FoldState()) {
        self.tracked = tracked
        self.fold = fold
        self.provider = provider
        self.developerDir = developerDir
        self.deadlines = deadlines
    }

    nonisolated var orientation: DeviceOrientation { tracked.value }

    /// Ops waiting for their turn (tests).
    var queuedOps: Int { line.count }

    func touch(udid: String, phase: TouchPhase, x: Double, y: Double) async throws {
        try await inTurn {
            let transport = try await transport(udid: udid)
            // Mapped at this op's turn: a foldable uses the lit screen's own orientation and targets that screen.
            // A held touch keeps the screen and orientation it went down with: move/up/cancel must reach the same screen
            // even when the lit screen changed since.
            let (orientation, target): (DeviceOrientation, UInt64) = if let held, phase != .down {
                (held.orientation, held.target)
            } else {
                fold.touchContext(tracked: tracked.value)
            }
            let point = CoordinateMapper.map(x: x, y: y, orientation: orientation, screenSize: CGSize(width: 1, height: 1))
            let event = Self.touchEvent(phase, x: point.x, y: point.y, target: target)
            switch phase {
            case .down:
                if let held { lift(held, on: transport) }
                held = nil
                let ticket = HIDTicket(.droppable)
                do {
                    try await deliver(event, ticket, on: transport)
                } catch {
                    lift(HeldTouch(ticket: ticket, x: point.x, y: point.y, target: target, orientation: orientation), on: transport)
                    throw error
                }
                held = HeldTouch(ticket: ticket, x: point.x, y: point.y, target: target, orientation: orientation)
            case .move:
                try await deliver(event, HIDTicket(.droppable), on: transport)
            case .up, .cancel:
                let owed = held != nil
                held = nil
                try await deliver(event, HIDTicket(owed ? .required : .droppable), on: transport)
            }
        }
    }

    func button(udid: String, _ button: HIDButton) async throws {
        try await inTurn {
            try await deliver(.button(button), HIDTicket(.droppable), on: transport(udid: udid))
        }
    }

    /// One `text` op: all its strokes as one event (typed whole or, on failure, with every held key released).
    func type(udid: String, _ strokes: [KeyStroke]) async throws {
        try await inTurn {
            try await deliver(.keys(strokes), HIDTicket(.droppable), on: transport(udid: udid))
        }
    }

    /// The target is computed at this op's turn, from what the previous ops left.
    func rotate(udid: String, _ direction: RotationDirection) async throws -> DeviceOrientation {
        try await inTurn { try await apply(fold.rotationBase(tracked: tracked.value).rotated(direction), udid: udid) }
    }

    /// Absolute: sends `value` even when it equals the tracked one (re-apply after a worker restart).
    func setOrientation(udid: String, _ value: DeviceOrientation) async throws -> DeviceOrientation {
        try await inTurn { try await apply(value, udid: udid) }
    }

    private func apply(_ target: DeviceOrientation, udid: String) async throws -> DeviceOrientation {
        // A foldable's guest takes its rotation as a vendor event (the Purple message does not make its apps adapt).
        if fold.isFoldable, let send = fold.orientationSender {
            do { try await send(udid, target) } catch let error as CancellationError { throw error } catch {
                throw HIDError.sendFailed("\(error)")
            }
            tracked.value = target
            // The lit cover's content may never turn, so its picture follows the pose we just asked for.
            if fold.snapshot.lit?.isMain == true { fold.coverRotated(to: target) }
            return target
        }
        try await deliver(.orientation(target), HIDTicket(.droppable), on: transport(udid: udid))
        tracked.value = target
        return target
    }

    /// Fire-and-forget `up` at the held point, sent only if its `down` was delivered (queued right behind it).
    private func lift(_ touch: HeldTouch, on transport: any HIDTransport) {
        transport.submit(Self.touchEvent(.up, x: touch.x, y: touch.y, target: touch.target),
                         ticket: HIDTicket(.ifDelivered(touch.ticket))) { _ in }
    }

    static func touchEvent(_ phase: TouchPhase, x: Double, y: Double, target: UInt64) -> HIDEvent {
        target == 0 ? .touch(phase, x: x, y: y, pointer: 0) : .screenTouch(phase, x: x, y: y, target: target)
    }

    /// Hands `event` to the transport (synchronously, inside this op's turn) and waits for the first of its outcome,
    /// its deadline and cancellation; the last two abandon the ticket.
    private func deliver(_ event: HIDEvent, _ ticket: HIDTicket, on transport: any HIDTransport) async throws {
        if ticket.dropsWhenAbandoned, Task.isCancelled { throw CancellationError() }
        let outcome = ResumeOnce<Void>()
        let expiry = DispatchWorkItem {
            ticket.abandon()
            outcome.resume(.failure(HIDError.timedOut))
        }
        defer { expiry.cancel() }
        let wait = FrameCaptureQueue.dispatchInterval(deadlines.timeout(for: event))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                outcome.install(continuation)
                transport.submit(event, ticket: ticket) { error in
                    outcome.resume(error.map { .failure($0) } ?? .success(()))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + wait, execute: expiry)
            }
        } onCancel: {
            ticket.abandon()
            outcome.resume(.failure(CancellationError()))
        }
    }

    private func transport(udid: String) async throws -> any HIDTransport {
        if let cached, cached.udid == udid { return cached.transport }
        let transport = try await provider.makeTransport(udid: udid, developerDir: developerDir.value)
        cached = (udid, transport)
        return transport
    }

    private func inTurn<Value: Sendable>(_ body: () async throws -> Value) async throws -> Value {
        if turnTaken {
            await withCheckedContinuation { line.append($0) }
        } else {
            turnTaken = true
        }
        defer { passTurn() }
        return try await body()
    }

    /// Hands the turn straight to the oldest waiter (it stays taken, so a newcomer queues behind).
    private func passTurn() {
        if line.isEmpty { turnTaken = false } else { line.removeFirst().resume() }
    }
}

/// The tracked orientation, readable without the actor (`hello` reports it, `uiTree` maps frames with it). One per
/// `WorkerOpTable`.
final class OrientationCell: @unchecked Sendable {
    private let lock = NSLock()
    private var current = DeviceOrientation.portrait

    var value: DeviceOrientation {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

extension WorkerOpTable {
    static let keyboardUnavailableReason =
        "the guest HID keyboard service cannot be reached (CoreSimulator device lookup or libxpc simulator bridge missing)"

    /// Registers `touch`, `button`, `rotate`, `orientationSet`, `text`, the `hid` / `rotation` / `keyboard` probes,
    /// `hello`'s `orientation` key (the tracked value) and `reason.keyboard` when that probe fails.
    public func withHID(_ provider: some HIDTransportProvider, deadlines: HIDDeadlines = .standard) -> WorkerOpTable {
        let controller = HIDController(provider: provider, developerDir: developerDir, deadlines: deadlines,
                                       tracked: orientation, fold: fold)
        let fold = self.fold
        let loader = self.loader
        let hid: @Sendable () -> Bool = { provider.isHIDAvailable(loader()) }
        let rotation: @Sendable () -> Bool = { provider.isRotationAvailable(loader()) }
        let keyboard: @Sendable () -> Bool = { provider.isKeyboardAvailable(loader()) }
        return registering("touch") { request in
            await Self.hidReply(request.id) {
                let (phase, x, y) = try HIDOpArgs.touch(request.args)
                guard hid() else { return .failure(request.id, "hid unavailable") }
                try await controller.touch(udid: request.udid, phase: phase, x: x, y: y)
                return .success(request.id)
            }
        }
        .registering("button") { request in
            await Self.hidReply(request.id) {
                let button = try HIDOpArgs.button(request.args)
                guard hid() else { return .failure(request.id, "hid unavailable") }
                try await controller.button(udid: request.udid, button)
                return .success(request.id)
            }
        }
        .registering("rotate") { request in
            await fold.performingOwnOp {
                await Self.hidReply(request.id) {
                    let direction = try HIDOpArgs.direction(request.args)
                    guard rotation() else { return .failure(request.id, "rotation unavailable") }
                    let turned = try await controller.rotate(udid: request.udid, direction)
                    if fold.isFoldable { await fold.afterRotate?() }
                    return Self.orientationReply(request.id, turned, fold: fold)
                }
            }
        }
        .registering("orientationSet") { request in
            await fold.performingOwnOp {
                await Self.hidReply(request.id) {
                    let value = try HIDOpArgs.orientation(request.args)
                    guard rotation() else { return .failure(request.id, "rotation unavailable") }
                    return Self.orientationReply(request.id, try await controller.setOrientation(udid: request.udid, value), fold: fold)
                }
            }
        }
        .registering("text") { request in
            await Self.hidReply(request.id) {
                let strokes = try TextOpArgs.strokes(request.args)
                guard keyboard() else { return .failure(request.id, "keyboard unavailable") }
                try await controller.type(udid: request.udid, strokes)
                return .success(request.id)
            }
        }
        .probing(CapabilityProbe(name: "hid") { provider.isHIDAvailable($0) })
        .probing(CapabilityProbe(name: "rotation") { provider.isRotationAvailable($0) })
        .probing(CapabilityProbe(name: "keyboard") { provider.isKeyboardAvailable($0) })
        .hooking(prepare: {}, reasons: {
            var extra = ["orientation": controller.orientation.rawValue]
            if !keyboard() { extra["reason.keyboard"] = Self.keyboardUnavailableReason }
            return extra
        })
    }

    /// `orientation`/`degrees` = what the picture shows (a foldable's lit screen); `deviceDegrees` = the tracked device
    /// rotation (the daemon re-applies only this one to a new worker: never a lit screen's own turn).
    private static func orientationReply(_ id: Int, _ orientation: DeviceOrientation, fold: FoldState) -> WorkerReply {
        let shown = fold.effectiveOrientation(tracked: orientation)
        return .success(id, ["orientation": shown.rawValue, "degrees": String(shown.degrees),
                             "deviceDegrees": String(orientation.degrees)])
    }

    private static func hidReply(_ id: Int, _ body: () async throws -> WorkerReply) async -> WorkerReply {
        do {
            return try await body()
        } catch let error as HIDOpArgs.Invalid {
            return .failure(id, error.message)
        } catch let error as HIDError {
            return .failure(id, error.description)
        } catch is CancellationError {
            return .failure(id, "cancelled")
        } catch {
            return .failure(id, "hid send failed: \(error)")
        }
    }
}

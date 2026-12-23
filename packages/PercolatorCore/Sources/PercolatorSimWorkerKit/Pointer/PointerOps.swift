import Darwin
import Foundation

/// Reaches one simulator's pointer. Every call blocks (only ever made off the cooperative pool) and runs in call order.
/// The pointer and its held buttons live as long as the connection `open` makes: `close`, or this process ending, is all
/// the cleanup there is.
protocol PointerSending: Sendable {
    /// The guest's services can be reached, and the device shows a pointer (an iPad).
    func isAvailable(udid: String, developerDir: String, frameworks: LoadedFrameworks?) -> Bool
    func open(udid: String, developerDir: String) throws(HIDError)
    func send(_ report: PointerReport, udid: String, developerDir: String) throws(HIDError)
    func close()
}

public enum PointerOp {
    /// Bound on one `pointer` op and on `hello`'s look at the device's kind.
    public static let limit: Duration = .seconds(5)
    static let unavailableReason = "no pointer: the device is not an iPad, or its input services can't be reached"

    enum Step: Equatable, Sendable {
        case begin, end
        case move(x: Double, y: Double)
        case buttons(UInt8)
        case scroll(dx: Double, dy: Double, phase: ScrollPhase?)
    }

    /// A finger scroll's; a wheel's step has none.
    enum ScrollPhase: String, Sendable { case began, changed, ended }

    static let maxDelta = 10_000.0

    static func step(_ args: [String: String]) throws(HIDOpArgs.Invalid) -> Step {
        switch args["kind"] {
        case "begin": return .begin
        case "end": return .end
        case "move":
            guard let x = args["x"].flatMap(Double.init), let y = args["y"].flatMap(Double.init),
                  (0...1).contains(x), (0...1).contains(y) else { throw HIDOpArgs.Invalid(message: "invalid pointer position") }
            return .move(x: x, y: y)
        case "scroll":
            guard let dx = args["dx"].flatMap(Double.init), let dy = args["dy"].flatMap(Double.init),
                  abs(dx) <= maxDelta, abs(dy) <= maxDelta else { throw HIDOpArgs.Invalid(message: "invalid pointer delta") }
            guard let name = args["phase"] else { return .scroll(dx: dx, dy: dy, phase: nil) }
            guard let phase = ScrollPhase(rawValue: name) else { throw HIDOpArgs.Invalid(message: "invalid scroll phase") }
            return .scroll(dx: dx, dy: dy, phase: phase)
        case "buttons":
            // Bits: 1 = primary, 2 = secondary.
            guard let mask = args["buttons"].flatMap(UInt8.init), mask <= 3 else { throw HIDOpArgs.Invalid(message: "invalid buttons") }
            return .buttons(mask)
        default: throw HIDOpArgs.Invalid(message: "invalid pointer kind")
        }
    }
}

/// The worker's pointer: where it is and which buttons it holds (every report carries both).
actor PointerController {
    private let sender: any PointerSending
    private let developerDir: LazyString
    private let limit: Duration
    private var active = false
    private var position = (x: 0.5, y: 0.5)
    private var buttons: UInt8 = 0
    /// Fractions of a point not scrolled yet: the guest takes whole ones only.
    private var owed = (x: 0.0, y: 0.0)
    /// A finger scroll whose `began` waits for its first whole point: iPadOS ignores a scroll that begins without moving.
    private var waitsToBegin = false

    init(sender: any PointerSending, developerDir: LazyString, limit: Duration) {
        self.sender = sender
        self.developerDir = developerDir
        self.limit = limit
    }

    func perform(_ step: PointerOp.Step, udid: String) async throws {
        let sender = sender, developerDir = developerDir.value
        switch step {
        case .begin:
            active = false
            buttons = 0
            owed = (0, 0)
            waitsToBegin = false
            try await run { () throws(HIDError) in try sender.open(udid: udid, developerDir: developerDir) }
            active = true
            return
        case .end:
            active = false
            return try await run { sender.close() }
        case .move, .buttons, .scroll:
            // A relaunched worker has no pointer: refused, so the client learns it is gone.
            guard active else { throw HIDError.unavailable("the pointer was not started") }
        }
        let now = mach_absolute_time()
        let reports: [PointerReport]
        if case .scroll(let dx, let dy, var phase) = step {
            if phase == .began {
                owed = (0, 0)
                waitsToBegin = true
            }
            owed = (owed.x + dx, owed.y + dy)
            let whole = (x: Int(owed.x), y: Int(owed.y))
            owed = (owed.x - Double(whole.x), owed.y - Double(whole.y))
            if phase != nil, waitsToBegin {
                // Over before it moved: nothing to end.
                if phase == .ended { waitsToBegin = false }
                guard whole != (0, 0), phase != .ended else { return }
                waitsToBegin = false
                phase = .began
            }
            // An end always goes.
            if whole == (0, 0), phase != .ended { return }
            reports = PointerWire.scroll(dx: whole.x, dy: whole.y, phase: phase, timestamp: now)
        } else {
            if case .move(let x, let y) = step { position = (x, y) }
            if case .buttons(let mask) = step { buttons = mask }
            reports = [PointerWire.position(x: position.x, y: position.y, buttons: buttons, timestamp: now)]
        }
        try await run { () throws(HIDError) in
            for report in reports { try sender.send(report, udid: udid, developerDir: developerDir) }
        }
    }

    private func run(_ work: @escaping @Sendable () throws(HIDError) -> Void) async throws {
        let outcome = await FoldBlocking.run(limit: limit) { () -> Result<Void, HIDError>? in
            do throws(HIDError) {
                try work()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        guard let outcome else { throw HIDError.timedOut }
        try outcome.get()
    }
}

extension WorkerOpTable {
    /// Registers `pointer {kind begin|move|buttons|scroll|end, x, y, dx, dy, phase, buttons}` and the `pointer` probe with its reason.
    /// The device's kind is read once per `hello`, bounded, before the probes run.
    public func withPointer(udid: String) -> WorkerOpTable {
        withPointer(SimPointerSender(), udid: udid)
    }

    func withPointer(_ sender: some PointerSending, udid: String, limit: Duration = PointerOp.limit) -> WorkerOpTable {
        let controller = PointerController(sender: sender, developerDir: developerDir, limit: limit)
        let available = PointerAvailability()
        let loader = self.loader, developerDir = self.developerDir
        let look: @Sendable () async -> Bool = {
            let found = await FoldBlocking.run(limit: limit) {
                sender.isAvailable(udid: udid, developerDir: developerDir.value, frameworks: loader())
            } ?? false
            // An iPad stays one: a slow or failed later look never takes a live pointer's events away.
            if available.value != true { available.value = found }
            return available.value ?? found
        }
        return registering("pointer") { request in
            do {
                let step = try PointerOp.step(request.args)
                var usable = available.value
                if usable == nil { usable = await look() }
                guard usable == true else { return .failure(request.id, "pointer unavailable") }
                try await controller.perform(step, udid: request.udid)
                return .success(request.id)
            } catch let error as HIDOpArgs.Invalid {
                return .failure(request.id, error.message)
            } catch let error as HIDError {
                return .failure(request.id, error.description)
            } catch {
                return .failure(request.id, "hid send failed: \(error)")
            }
        }
        .probing(CapabilityProbe(name: "pointer") { _ in available.value == true })
        .hooking(prepare: { _ = await look() }, reasons: {
            available.value == true ? [:] : ["reason.pointer": PointerOp.unavailableReason]
        })
    }
}

/// `hello`'s last look: nil before the first one.
private final class PointerAvailability: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Bool?
    var value: Bool? {
        get { lock.withLock { last } }
        set { lock.withLock { last = newValue } }
    }
}

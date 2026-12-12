import CoreGraphics
import Foundation

/// The device's physical orientation, as quarter turns clockwise from portrait (the device turned clockwise lands in
/// `landscapeRight`, home indicator on the displayed left: UIDeviceOrientation naming).
public enum DeviceOrientation: String, CaseIterable, Sendable {
    case portrait, landscapeRight, portraitUpsideDown, landscapeLeft

    public var quarterTurns: Int {
        switch self {
        case .portrait: 0
        case .landscapeRight: 1
        case .portraitUpsideDown: 2
        case .landscapeLeft: 3
        }
    }

    /// Clockwise turns from portrait × 90: landscapeRight 90, portraitUpsideDown 180, landscapeLeft 270 (the
    /// `CoordinateMapper` convention). The `degrees` the orientation ops reply with.
    public var degrees: Int { quarterTurns * 90 }

    public init(quarterTurns: Int) {
        let turns = ((quarterTurns % 4) + 4) % 4
        self = Self.allCases.first { $0.quarterTurns == turns } ?? .portrait
    }

    /// `right` = clockwise.
    public func rotated(_ direction: RotationDirection) -> DeviceOrientation {
        DeviceOrientation(quarterTurns: quarterTurns + (direction == .right ? 1 : -1))
    }

    /// The GSEvent orientation value (= UIDeviceOrientation raw value; landscapeRight = 4 verified live, Xcode 27).
    public var purpleValue: UInt32 {
        switch self {
        case .portrait: 1
        case .portraitUpsideDown: 2
        case .landscapeLeft: 3
        case .landscapeRight: 4
        }
    }
}

public enum RotationDirection: String, Sendable { case left, right }

public enum TouchPhase: String, Sendable { case down, move, up, cancel }

public enum HIDButton: String, Sendable, CaseIterable { case home, lock, volumeUp, volumeDown }

/// One input event for the transport. Touch coordinates are normalised 0–1 in the device's PORTRAIT frame (already
/// mapped from the displayed orientation by `CoordinateMapper`). `keys`: one `text` op's strokes, typed in order on
/// the keyboard feature (never leaves a key held).
public enum HIDEvent: Equatable, Sendable {
    case touch(TouchPhase, x: Double, y: Double, pointer: Int)
    /// A touch on a non-main screen (`TouchTarget`): coordinates normalised 0-1 in that screen's PORTRAIT frame.
    case screenTouch(TouchPhase, x: Double, y: Double, target: UInt64)
    case button(HIDButton)
    case orientation(DeviceOrientation)
    case keys([KeyStroke])
}

public enum HIDError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case sendFailed(String)
    case timedOut

    public var description: String {
        switch self {
        case .unavailable(let why): "hid unavailable: \(why)"
        case .sendFailed(let why): "hid send failed: \(why)"
        case .timedOut: "hid timed out"
        }
    }
}

/// Delivers events to one simulator, in `submit` order (callers serialise submits: `HIDController`).
///
/// `submit` only enqueues and returns at once. When the transport reaches the event it first calls `ticket.claim()`:
/// false = the caller gave up (timeout/cancel) before delivery started, so the event is dropped and `done` is never
/// called. Otherwise the event is delivered and `done` called once (nil = transmitted). Implementations never crash on
/// a failed send. A claimed event is delivered whole: a button press always sends its release.
public protocol HIDTransport: Sendable {
    func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void)
}

/// One submitted event's hand-off between its caller and the transport: decides whether a late delivery still
/// happens after the caller stopped waiting.
public final class HIDTicket: @unchecked Sendable {
    public enum Policy: Sendable {
        /// Dropped if abandoned before delivery started.
        case droppable
        /// Always delivered (an `up` owed for a delivered `down`).
        case required
        /// Delivered iff that earlier ticket was delivered (the best-effort release of an abandoned `down`).
        case ifDelivered(HIDTicket)
    }

    private enum State { case waiting, claimed, abandoned, dropped }

    private let lock = NSLock()
    private let policy: Policy
    private var state = State.waiting

    public init(_ policy: Policy) { self.policy = policy }

    /// Transport side, once, when delivery would start: true = deliver.
    public func claim() -> Bool {
        var earlierDelivered = false
        if case .ifDelivered(let earlier) = policy { earlierDelivered = earlier.wasDelivered }
        return lock.withLock {
            let deliver = switch policy {
            case .droppable: state != .abandoned
            case .required: true
            case .ifDelivered: earlierDelivered
            }
            state = deliver ? .claimed : .dropped
            return deliver
        }
    }

    /// Caller side: it stopped waiting. No effect once claimed.
    func abandon() { lock.withLock { if state == .waiting { state = .abandoned } } }

    var wasDelivered: Bool { lock.withLock { state == .claimed } }

    var dropsWhenAbandoned: Bool {
        if case .droppable = policy { return true }
        return false
    }
}

/// Decides the `hid`, `rotation` and `keyboard` capabilities and makes the transport for a device.
public protocol HIDTransportProvider: Sendable {
    func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    /// Default: same as `hid` (the keyboard feature is reached the same way as the digitizer).
    func isKeyboardAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    /// Throws `HIDError.unavailable` when the device cannot be reached (not cached: retried).
    func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport
}

extension HIDTransportProvider {
    public func isKeyboardAvailable(_ frameworks: LoadedFrameworks?) -> Bool { isHIDAvailable(frameworks) }
}

/// Maps a point normalised in the displayed orientation onto the portrait screen the digitizer reports in.
public enum CoordinateMapper {
    public static func map(x: Double, y: Double, orientation: DeviceOrientation, screenSize: CGSize) -> CGPoint {
        let (u, v): (Double, Double) = switch orientation {
        case .portrait: (x, y)
        case .portraitUpsideDown: (1 - x, 1 - y)
        case .landscapeRight: (y, 1 - x)
        case .landscapeLeft: (1 - y, x)
        }
        return CGPoint(x: u * screenSize.width, y: v * screenSize.height)
    }

    /// The inverse of `map` on the unit square: portrait (u, v) → displayed (x, y). Accessibility frames of an app
    /// that stayed portrait are mapped with it (`ScreenGeometry`).
    public static func unmap(u: Double, v: Double, orientation: DeviceOrientation) -> CGPoint {
        switch orientation {
        case .portrait: CGPoint(x: u, y: v)
        case .portraitUpsideDown: CGPoint(x: 1 - u, y: 1 - v)
        case .landscapeRight: CGPoint(x: 1 - v, y: u)
        case .landscapeLeft: CGPoint(x: v, y: 1 - u)
        }
    }
}

/// Argument parsing for `touch`, `button`, `rotate`. Messages are the `ok:false` texts.
enum HIDOpArgs {
    struct Invalid: Error { let message: String }

    static func touch(_ args: [String: String]) throws(Invalid) -> (TouchPhase, Double, Double) {
        guard let phase = args["phase"].flatMap(TouchPhase.init(rawValue:)) else { throw Invalid(message: "invalid phase") }
        guard let x = unit(args["x"]), let y = unit(args["y"]) else { throw Invalid(message: "invalid coordinates") }
        if let text = args["pointer"] {
            guard let pointer = Int(text), (0...9).contains(pointer) else { throw Invalid(message: "invalid pointer") }
            // One finger only: the daemon sends one event per op, pairing two pointers would need held state here.
            guard pointer == 0 else { throw Invalid(message: "multi-touch not supported") }
        }
        return (phase, x, y)
    }

    static func button(_ args: [String: String]) throws(Invalid) -> HIDButton {
        guard let button = args["name"].flatMap(HIDButton.init(rawValue:)) else { throw Invalid(message: "invalid button") }
        return button
    }

    static func direction(_ args: [String: String]) throws(Invalid) -> RotationDirection {
        guard let direction = args["direction"].flatMap(RotationDirection.init(rawValue:)) else {
            throw Invalid(message: "invalid direction")
        }
        return direction
    }

    static func orientation(_ args: [String: String]) throws(Invalid) -> DeviceOrientation {
        guard let value = args["value"].flatMap(DeviceOrientation.init(rawValue:)) else {
            throw Invalid(message: "invalid orientation")
        }
        return value
    }

    private static func unit(_ text: String?) -> Double? {
        guard let text, let value = Double(text), value.isFinite, (0...1).contains(value) else { return nil }
        return value
    }
}

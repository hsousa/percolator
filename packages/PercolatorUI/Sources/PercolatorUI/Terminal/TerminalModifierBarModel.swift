import CoreGraphics
import Foundation

/// A key on the iOS terminal's modifier bar (#443), above the software keyboard: esc, ctrl, alt, tab, the arrows and a
/// few symbols the keyboard hides. Pure: the UIKit bar (`TerminalModifierBar`) only draws `TerminalModifierBarModel`.
public enum TerminalBarKey: Hashable, Sendable {
    case escape, control, alternate, tab, left, up, down, right
    case text(String)

    /// The bar left to right, in groups (a separator between them).
    public static let groups: [[TerminalBarKey]] = [
        [.escape, .control, .alternate, .tab],
        [.left, .up, .down, .right],
        [.text("~"), .text("|"), .text("/"), .text("-")],
    ]

    public var title: String {
        switch self {
        case .escape: "esc"
        case .control: "ctrl"
        case .alternate: "alt"
        case .tab: "tab"
        case .left: "←"
        case .up: "↑"
        case .down: "↓"
        case .right: "→"
        case .text(let text): text
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .escape: String(localized: "Escape", bundle: .module)
        case .control: String(localized: "Control", bundle: .module)
        case .alternate: String(localized: "Alt", bundle: .module)
        case .tab: String(localized: "Tab", bundle: .module)
        case .left: String(localized: "Left Arrow", bundle: .module)
        case .up: String(localized: "Up Arrow", bundle: .module)
        case .down: String(localized: "Down Arrow", bundle: .module)
        case .right: String(localized: "Right Arrow", bundle: .module)
        case .text(let text): text
        }
    }

    public var accessibilityIdentifier: String {
        switch self {
        case .escape: "terminal-key-esc"
        case .control: "terminal-key-ctrl"
        case .alternate: "terminal-key-alt"
        case .tab: "terminal-key-tab"
        case .left: "terminal-key-left"
        case .up: "terminal-key-up"
        case .down: "terminal-key-down"
        case .right: "terminal-key-right"
        case .text(let text): "terminal-key-\(text)"
        }
    }

    /// What the key sends with the modifiers held, as xterm encodes it (legacy, not the kitty protocol); nil for ctrl and
    /// alt, which only latch. Arrows: `CSI 1;m X` with a modifier, else SS3 in application cursor mode, CSI otherwise.
    /// Alt prefixes ESC; ctrl turns a character with a control code into it (others go plain).
    public func bytes(control: Bool, alternate: Bool, applicationCursor: Bool) -> [UInt8]? {
        let esc: UInt8 = 0x1B
        let base: [UInt8]
        switch self {
        case .control, .alternate: return nil
        case .escape: base = [esc]
        case .tab: base = [0x09]
        case .up, .down, .right, .left:
            let final: UInt8 = switch self {
            case .up: 0x41
            case .down: 0x42
            case .right: 0x43
            default: 0x44
            }
            guard control || alternate else { return applicationCursor ? [esc, 0x4F, final] : [esc, 0x5B, final] }
            let modifier = 1 + (alternate ? 2 : 0) + (control ? 4 : 0)
            return [esc, 0x5B, 0x31, 0x3B] + Array(String(modifier).utf8) + [final]
        case .text(let text):
            base = control ? text.unicodeScalars.flatMap { Self.controlCode(for: $0).map { [$0] } ?? Array(String($0).utf8) } : Array(text.utf8)
        }
        return alternate ? [esc] + base : base
    }

    /// xterm's control codes: letters and `@[\]^_` map to `& 0x1F`, space to NUL, `?` to DEL, `/` to `^_` and `~` to `^^`.
    static func controlCode(for scalar: Unicode.Scalar) -> UInt8? {
        switch scalar {
        case "a" ... "z", "A" ... "Z", "@", "[", "\\", "]", "^", "_": UInt8(scalar.value & 0x1F)
        case " ": 0x00
        case "?": 0x7F
        case "/": 0x1F
        case "~": 0x1E
        default: nil
        }
    }
}

/// One of the bar's latching modifiers (ctrl, alt). A tap arms it for the next key; a second tap within
/// `doubleTapInterval` locks it until tapped again; a tap on an armed or locked one releases it. A key typed while
/// armed uses it up; a locked one stays.
public struct TerminalModifierLatch: Equatable, Sendable {
    public enum State: Equatable, Sendable { case off, armed, locked }

    public static let doubleTapInterval: Duration = .milliseconds(350)
    public private(set) var state: State = .off
    private var armedAt: ContinuousClock.Instant?

    public init() {}

    /// Held for the next key (armed or locked).
    public var isActive: Bool { state != .off }

    public mutating func tap(at now: ContinuousClock.Instant = .now) {
        switch state {
        case .off:
            state = .armed
            armedAt = now
        case .armed:
            if let armedAt, now - armedAt <= Self.doubleTapInterval { state = .locked } else { state = .off }
            armedAt = nil
        case .locked:
            state = .off
        }
    }

    /// A key went out with this modifier: an armed one is spent.
    public mutating func used() {
        if state == .armed { state = .off }
        armedAt = nil
    }
}

/// The bar's state: the two latches and what a key press sends.
public struct TerminalModifierBarModel: Equatable, Sendable {
    public var control = TerminalModifierLatch()
    public var alternate = TerminalModifierLatch()

    public init() {}

    /// The least a software keyboard takes on screen, above which the keyboard area holds more than the bar.
    public static let softwareKeyboardMinimum: CGFloat = 100

    /// The bar rides the software keyboard only: with a hardware keyboard the keyboard area would hold the bar alone (or
    /// a floating shortcuts pill), and its own keys reach the terminal. `keyboardHeight`: the keyboard area on screen,
    /// bar included; `barHeight`: what the bar takes of it now (0 collapsed). Whether a hardware keyboard exists says
    /// nothing (the simulator always has the Mac's, software keyboard or not).
    public static func showsBar(keyboardHeight: CGFloat, barHeight: CGFloat) -> Bool {
        keyboardHeight - barHeight > softwareKeyboardMinimum
    }

    /// A bar key pressed: ctrl/alt latch (nil: nothing to send); any other key returns its bytes and uses up the armed
    /// modifiers. `applicationCursor`: the program's cursor-key mode (DECCKM).
    public mutating func press(
        _ key: TerminalBarKey, applicationCursor: Bool, at now: ContinuousClock.Instant = .now
    ) -> [UInt8]? {
        switch key {
        case .control:
            control.tap(at: now)
            return nil
        case .alternate:
            alternate.tap(at: now)
            return nil
        default:
            let bytes = key.bytes(control: control.isActive, alternate: alternate.isActive, applicationCursor: applicationCursor)
            typed()
            return bytes
        }
    }

    /// A key went out through the keyboard (SwiftTerm applied the modifiers): armed ones are spent, locked ones stay.
    public mutating func typed() {
        control.used()
        alternate.used()
    }
}

/// Where a touch lands on the terminal's grid (#443: a tap on a link opens it). SwiftTerm's cell size is internal, so it
/// is computed as SwiftTerm does (`computeFontDimensions`: the width of "W" snapped to the pixel grid, the line height
/// rounded up to it).
public enum TerminalCellGeometry {
    public static func cellSize(advance: CGFloat, ascent: CGFloat, descent: CGFloat, leading: CGFloat, scale: CGFloat) -> CGSize {
        let scale = max(scale, 1)
        let width = (advance * scale).rounded() / scale
        let height = ceil(ceil(ascent + descent + leading) * scale) / scale
        return CGSize(width: max(1, width), height: max(min(height, 8192), 1))
    }

    /// The cell under `point` (top-left origin in the view's bounds); nil outside the grid.
    public static func cell(at point: CGPoint, cellSize: CGSize, cols: Int, rows: Int) -> (col: Int, row: Int)? {
        guard point.x >= 0, point.y >= 0, cellSize.width > 0, cellSize.height > 0 else { return nil }
        let col = Int(point.x / cellSize.width)
        let row = Int(point.y / cellSize.height)
        guard col < cols, row < rows else { return nil }
        return (col, row)
    }

    /// A tap on a link opens it, unless the program tracks the mouse: then the tap is its click.
    public static func tapOpensLink(mouseReporting: TerminalScreenState.MouseReporting) -> Bool {
        mouseReporting == .off
    }
}

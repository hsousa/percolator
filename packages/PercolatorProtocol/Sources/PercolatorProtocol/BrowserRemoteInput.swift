import Foundation

/// Remote viewer input (#317): positions are fractions 0...1 of the page (the host maps them with the pane size and
/// page zoom), wheel deltas fractions of the page (CDP sign: positive dy scrolls down). The daemon re-validates with
/// `validated()` and re-marshals to host args; nothing raw reaches the host.
public enum BrowserRemoteInput: Codable, Hashable, Sendable {
    public static let maxTextBytes = 16 << 10
    public static let maxComposeBytes = 4 << 10
    public static let maxNameBytes = 32
    public static let maxWheel = 10.0
    /// `modifiers` mask (shift 1, control 2, option 4, command 8; no Caps Lock bit), = host `kMaxRemoteMods`.
    public static let maxModifiers = 15
    /// Most commands on one key (an AppKit key binding may name several selectors).
    public static let maxCommands = 8
    /// Modifier keys alone (#545): DOM `code` → its `key`. Such a key is exactly a down/up of that name with no text and
    /// no commands (= host `IsRemoteModifier`), takes no tab over, and the host gives Left/Right its CDP `location`.
    public static let modifierKeys: [String: String] = [
        "ShiftLeft": "Shift", "ShiftRight": "Shift", "ControlLeft": "Control", "ControlRight": "Control", "AltLeft": "Alt",
        "AltRight": "Alt", "MetaLeft": "Meta", "MetaRight": "Meta", "CapsLock": "CapsLock",
    ]
    /// Editing commands a remote key may run (CDP `Input.dispatchKeyEvent` `commands`; Cocoa selector names without the
    /// colon, exact case). Mirrors the host's `kRemoteCommands` (`hostAllowlistMatches`). Navigation, deletion and
    /// selection only (Task 9b, measured: ⌘-arrows and ⌘⌫ do nothing without their command): no clipboard, no kill
    /// ring (yank), no text insertion (insertTab types a tab where the bare Tab key moves focus; Return and Tab work bare).
    public static let allowedCommands: Set<String> = {
        let moves = [
            "moveUp", "moveDown", "moveLeft", "moveRight", "moveForward", "moveBackward", "moveWordLeft", "moveWordRight",
            "moveWordForward", "moveWordBackward", "moveToBeginningOfLine", "moveToEndOfLine", "moveToLeftEndOfLine",
            "moveToRightEndOfLine", "moveToBeginningOfParagraph", "moveToEndOfParagraph", "moveToBeginningOfDocument",
            "moveToEndOfDocument",
        ]
        let others = [
            "selectAll", "undo", "redo", "deleteBackward", "deleteForward", "deleteBackwardByDecomposingPreviousCharacter",
            "deleteWordBackward", "deleteWordForward", "deleteToBeginningOfLine", "deleteToEndOfLine",
            "deleteToBeginningOfParagraph", "deleteToEndOfParagraph", "moveParagraphForwardAndModifySelection",
            "moveParagraphBackwardAndModifySelection", "pageUp", "pageDown", "pageUpAndModifySelection",
            "pageDownAndModifySelection", "scrollPageUp", "scrollPageDown", "scrollLineUp", "scrollLineDown",
            "scrollToBeginningOfDocument", "scrollToEndOfDocument",
        ]
        return Set(moves + moves.map { $0 + "AndModifySelection" } + others)
    }()

    public enum MouseType: String, Codable, Hashable, Sendable { case down, up, move }
    public enum Button: String, Codable, Hashable, Sendable { case none, left, middle, right }
    public enum KeyType: String, Codable, Hashable, Sendable { case down, up, char }

    public struct Mouse: Codable, Hashable, Sendable {
        public var type: MouseType
        public var button: Button
        public var x: Double
        public var y: Double
        public var clicks: Int
        public var modifiers: Int
        public init(type: MouseType, button: Button, x: Double, y: Double, clicks: Int, modifiers: Int) {
            self.type = type
            self.button = button
            self.x = x
            self.y = y
            self.clicks = clicks
            self.modifiers = modifiers
        }
    }

    public struct Wheel: Codable, Hashable, Sendable {
        public var x: Double
        public var y: Double
        public var dx: Double
        public var dy: Double
        public var modifiers: Int
        public init(x: Double, y: Double, dx: Double, dy: Double, modifiers: Int) {
            self.x = x
            self.y = y
            self.dx = dx
            self.dy = dy
            self.modifiers = modifiers
        }
    }

    public struct Key: Codable, Hashable, Sendable {
        public var type: KeyType
        public var vk: Int
        public var code: String
        public var key: String
        public var text: String
        public var modifiers: Int
        public var commands: [String]
        /// A modifier key alone (`modifierKeys` code; `validated()` makes it exactly that key).
        public var isModifier: Bool { BrowserRemoteInput.modifierKeys[code] != nil }
        public init(type: KeyType, vk: Int, code: String, key: String, text: String, modifiers: Int, commands: [String]) {
            self.type = type
            self.vk = vk
            self.code = code
            self.key = key
            self.text = text
            self.modifiers = modifiers
            self.commands = commands
        }
    }

    /// IME composition: `start...end` = selection inside `text` (UTF-16 offsets).
    public struct Compose: Codable, Hashable, Sendable {
        public var text: String
        public var start: Int
        public var end: Int
        public init(text: String, start: Int, end: Int) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    case mouse(Mouse), wheel(Wheel), key(Key), text(String), compose(Compose), copy, cut

    private enum Kind: String, Codable { case mouse, wheel, key, text, compose, copy, cut }
    private enum CodingKeys: String, CodingKey { case kind, mouse, wheel, key, text, compose }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .mouse: self = .mouse(try c.decode(Mouse.self, forKey: .mouse))
        case .wheel: self = .wheel(try c.decode(Wheel.self, forKey: .wheel))
        case .key: self = .key(try c.decode(Key.self, forKey: .key))
        case .text: self = .text(try c.decode(String.self, forKey: .text))
        case .compose: self = .compose(try c.decode(Compose.self, forKey: .compose))
        case .copy: self = .copy
        case .cut: self = .cut
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .mouse(let value):
            try c.encode(Kind.mouse, forKey: .kind)
            try c.encode(value, forKey: .mouse)
        case .wheel(let value):
            try c.encode(Kind.wheel, forKey: .kind)
            try c.encode(value, forKey: .wheel)
        case .key(let value):
            try c.encode(Kind.key, forKey: .kind)
            try c.encode(value, forKey: .key)
        case .text(let value):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(value, forKey: .text)
        case .compose(let value):
            try c.encode(Kind.compose, forKey: .kind)
            try c.encode(value, forKey: .compose)
        case .copy: try c.encode(Kind.copy, forKey: .kind)
        case .cut: try c.encode(Kind.cut, forKey: .kind)
        }
    }

    /// Always true: remote input never needs the host app focused (takeover rules live in Core).
    public var isFocusFree: Bool { true }

    /// Positions clamped to 0...1, wheel deltas to +-`maxWheel`; everything else out of bounds throws.
    public func validated() throws(BrowserRemoteInputError) -> BrowserRemoteInput {
        func fraction(_ value: Double) throws(BrowserRemoteInputError) -> Double {
            guard value.isFinite else { throw .notFinite }
            return min(max(value, 0), 1)
        }
        func mods(_ value: Int) throws(BrowserRemoteInputError) -> Int {
            guard (0...BrowserRemoteInput.maxModifiers).contains(value) else { throw .outOfRange("modifiers") }
            return value
        }
        func name(_ value: String, _ field: String, max: Int) throws(BrowserRemoteInputError) {
            guard value.utf8.count <= max else { throw .tooLong(field) }
            guard !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { throw .malformed(field) }
        }
        switch self {
        case .mouse(var mouse):
            mouse.x = try fraction(mouse.x)
            mouse.y = try fraction(mouse.y)
            mouse.modifiers = try mods(mouse.modifiers)
            switch mouse.type {
            case .down, .up:
                guard mouse.button != .none else { throw .outOfRange("button") }
                guard (1...3).contains(mouse.clicks) else { throw .outOfRange("clicks") }
            case .move:
                guard mouse.clicks == 0 else { throw .outOfRange("clicks") }
            }
            return .mouse(mouse)
        case .wheel(var wheel):
            wheel.x = try fraction(wheel.x)
            wheel.y = try fraction(wheel.y)
            wheel.modifiers = try mods(wheel.modifiers)
            guard wheel.dx.isFinite, wheel.dy.isFinite else { throw .notFinite }
            wheel.dx = min(max(wheel.dx, -Self.maxWheel), Self.maxWheel)
            wheel.dy = min(max(wheel.dy, -Self.maxWheel), Self.maxWheel)
            return .wheel(wheel)
        case .key(var key):
            guard (0...255).contains(key.vk) else { throw .outOfRange("vk") }
            try name(key.code, "code", max: Self.maxNameBytes)
            try name(key.key, "key", max: Self.maxNameBytes)
            guard key.text.utf8.count <= BrowserHostInput.maxCharsBytes else { throw .tooLong("text") }
            key.modifiers = try mods(key.modifiers)
            guard key.commands.count <= Self.maxCommands else { throw .tooLong("commands") }
            guard Set(key.commands).count == key.commands.count else { throw .malformed("commands") }
            if let bad = key.commands.first(where: { !Self.allowedCommands.contains($0) }) {
                throw .commandNotAllowed(String(bad.prefix(Self.maxNameBytes)))
            }
            if let name = Self.modifierKeys[key.code] {
                guard key.key == name, key.text.isEmpty, key.commands.isEmpty, key.type != .char else { throw .malformed("key") }
            }
            return .key(key)
        case .text(let text):
            guard text.utf8.count <= Self.maxTextBytes else { throw .tooLong("text") }
            return self
        case .compose(let compose):
            guard compose.text.utf8.count <= Self.maxComposeBytes else { throw .tooLong("text") }
            let units = compose.text.utf16.count
            guard compose.end >= 0, compose.end <= units else { throw .outOfRange("end") }
            guard compose.start >= 0, compose.start <= compose.end else { throw .outOfRange("start") }
            return self
        case .copy, .cut:
            return self
        }
    }
}

public enum BrowserRemoteInputError: Error, Equatable, Sendable {
    case notFinite
    case outOfRange(String)
    case tooLong(String)
    case malformed(String)
    case commandNotAllowed(String)

    public var message: String {
        switch self {
        case .notFinite: "Remote input positions must be finite numbers"
        case .outOfRange(let field): "Remote input \(field) is out of range"
        case .tooLong(let field): "Remote input \(field) is too long"
        case .malformed(let field): "Remote input \(field) is malformed"
        case .commandNotAllowed(let command): "Remote key command \(command) isn't allowed (editing and navigation commands only)"
        }
    }
}

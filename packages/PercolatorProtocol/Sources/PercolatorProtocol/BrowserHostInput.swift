import Foundation

/// Why a `BrowserHostInput` description was refused. Mirrors the host's `input_policy.{h,cc}` (#341) for key codes, chars,
/// mods, clicks and numbers, plus the host's `calls` size limits (protocol `kMaxCallsValue`, tab.mm `kMaxCalls` /
/// `kMaxCallText`). Not mirrored: the `calls` JSON shape (non-array → host `invalidRequest`) and per-call fields (bad
/// `op`/`sel` are dropped host-side). Where the host silently drops (> 64 calls, a call text over 16 KiB) this refuses.
public enum BrowserHostInputError: Error, Sendable, Equatable {
    /// Not in the host's key-code table (Fn 0x3F, 0x34, 0x7F, > 0x7F, ...).
    case keyCodeNotAllowed(UInt16)
    /// `chars` / `charsIgnoring` over 16 UTF-8 bytes.
    case charsTooLong
    /// C0 control (except CR, TAB), C1 control, or U+F700...U+F8FF with a non-function key code.
    case charsInvalid
    /// Modifier mask over `BrowserHostInput.modsMask`.
    case modsOutOfRange(UInt8)
    /// Click count outside 1...3.
    case clicksOutOfRange(Int)
    /// NaN or infinity.
    case notFinite
    /// Negative x or y (the host would clamp to 0; the daemon never sends one).
    case negativeCoordinate
    /// Decimal text over the host's 64-byte argument limit.
    case numberTooLong
    /// `calls` over the host's limits: whole JSON text over `maxCallsBytes`, more than `maxCalls` calls, or a call's
    /// `s` over `maxCallTextUTF16` UTF-16 units.
    case callsTooLong
    /// A field missing, unknown or not in its form (#319, `init(args:)`); carries its name ("too many fields" over
    /// `maxArgs`).
    case malformed(String)
    /// `magnification` outside `BrowserHostInput.minMagnification...maxMagnification`.
    case magnificationOutOfRange
    /// A modifier key (#373) with chars, repeat or calls, or whose phase disagrees with its bit in mods.
    case modifierKeyInvalid
}

/// One Person-path `input` description for the host (`BrowserHostOp.input`, #341): never raw event bytes, the host builds
/// the NSEvent. Construction validates; `args()` is the canonical wire form. Lives in Protocol (#323) so viewers build
/// typed input and the daemon validates `browser.input` with the same rules.
public enum BrowserHostInput: Sendable, Equatable {
    case key(Key)
    case mouse(Mouse)
    case scroll(Scroll)
    /// Trackpad pinch (`NSEvent.magnification`), host `input{type:magnify,...}` (#345).
    case magnify(Magnify)
    /// Recorded NSTextInputClient calls outside a key press (IME candidate picked with the mouse, Press and Hold,
    /// dictation), host `input{type:text,calls}` (#323).
    case text(Text)
    /// The page has the viewer's keyboard focus (pane first responder in a key window), host `input{type:focus,on}`.
    case focus(Bool)

    public var isFocus: Bool {
        if case .focus = self { return true }
        return false
    }

    /// The pointer passing over the page, no button held (#1678).
    public var isHover: Bool {
        if case .mouse(let mouse) = self { return mouse.phase == .move }
        return false
    }

    /// The person driving the page (takes a tab over from the agent): everything but focus, a hover (#1678) and a modifier
    /// key alone (⌘ on the way to ⌘Tab, a Caps Lock toggle, the ups before a blur; #373).
    public var takesOver: Bool {
        switch self {
        case .focus: false
        case .mouse: !isHover
        case .key(let key): BrowserHostInput.modifierBit(key.code) == nil
        default: true
        }
    }

    /// Host limits (`input_policy.h`).
    public static let maxArgBytes = 64
    public static let maxCharsBytes = 16
    /// shift 1, control 2, option 4, command 8, Caps Lock on 16 (`capsLock`, #373).
    public static let modsMask: UInt8 = 31
    public static let maxScrollDelta = 10000.0
    /// Allowed `magnification` per pinch event, `minMagnification...maxMagnification` (a real trackpad event is
    /// ~0.01...0.3 in magnitude). Chromium applies factor 1 + m, so m <= -1 would be a zero/negative zoom factor.
    public static let minMagnification = -0.99
    public static let maxMagnification = 10.0

    /// Virtual key codes the host accepts: ANSI block 0x00...0x32, delete 0x33, escape 0x35, keypad 0x41...0x5C and the
    /// function/navigation keys below. Mirror of `IsAllowedKeyCode` / `kFunctionKeys`.
    public static let functionKeyCodes: Set<UInt16> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x73, 0x74, 0x75, 0x77, 0x79, 0x7B, 0x7C, 0x7D, 0x7E,
    ]

    /// Mods bit for Caps Lock on (#373; the host sets `NSEventModifierFlagCapsLock`).
    public static let capsLock: UInt8 = 16

    /// A modifier key's mods bit (#373), = host `ModifierKeyBit`: right ⌘ 0x36 / ⌘ 0x37 = 8, ⇧ 0x38 / 0x3C = 1, Caps Lock
    /// 0x39 = 16, ⌥ 0x3A / 0x3D = 4, ⌃ 0x3B / 0x3E = 2; nil for any other code (Fn 0x3F included).
    public static func modifierBit(_ code: UInt16) -> UInt8? {
        switch code {
        case 0x36, 0x37: 8
        case 0x38, 0x3C: 1
        case 0x39: capsLock
        case 0x3A, 0x3D: 4
        case 0x3B, 0x3E: 2
        default: nil
        }
    }

    public static func isAllowedKeyCode(_ code: UInt16) -> Bool {
        code <= 0x32 || code == 0x33 || code == 0x35 || (0x41...0x5C).contains(code) || functionKeyCodes.contains(code)
            || modifierBit(code) != nil
    }

    public struct Key: Sendable, Equatable {
        public let down: Bool
        public let code: UInt16
        public let chars: String
        public let charsIgnoring: String
        public let mods: UInt8
        public let isRepeat: Bool
        /// Recorded NSTextInputClient calls, JSON array text (size limits checked here, shape host-side).
        public let calls: String?

        public init(down: Bool, code: UInt16, chars: String = "", charsIgnoring: String = "", mods: UInt8 = 0,
                    isRepeat: Bool = false, calls: String? = nil) throws {
            guard BrowserHostInput.isAllowedKeyCode(code) else { throw BrowserHostInputError.keyCodeNotAllowed(code) }
            let function = BrowserHostInput.functionKeyCodes.contains(code)
            try BrowserHostInput.checkChars(chars, functionKey: function)
            try BrowserHostInput.checkChars(charsIgnoring, functionKey: function)
            try BrowserHostInput.checkMods(mods)
            if let calls { try BrowserHostInput.checkCalls(calls) }
            // A modifier alone is a flagsChanged event: down iff its bit is set (Chromium's reading), nothing typed.
            if let bit = BrowserHostInput.modifierBit(code) {
                guard chars.isEmpty, charsIgnoring.isEmpty, !isRepeat, calls == nil, down == (mods & bit != 0) else {
                    throw BrowserHostInputError.modifierKeyInvalid
                }
            }
            self.down = down
            self.code = code
            self.chars = chars
            self.charsIgnoring = charsIgnoring
            self.mods = mods
            self.isRepeat = isRepeat
            self.calls = calls
        }
    }

    public enum MousePhase: String, Sendable, Equatable { case down, up, move, drag }
    public enum MouseButton: String, Sendable, Equatable { case left, right, other }

    public struct Mouse: Sendable, Equatable {
        public let phase: MousePhase
        public let button: MouseButton
        /// Pane points, top-left origin (the host clamps to the tab size).
        public let x: Double
        public let y: Double
        public let clicks: Int
        public let mods: UInt8

        public init(phase: MousePhase, button: MouseButton = .left, x: Double, y: Double, clicks: Int = 1,
                    mods: UInt8 = 0) throws {
            try BrowserHostInput.checkCoordinate(x)
            try BrowserHostInput.checkCoordinate(y)
            guard (1...3).contains(clicks) else { throw BrowserHostInputError.clicksOutOfRange(clicks) }
            try BrowserHostInput.checkMods(mods)
            self.phase = phase
            self.button = button
            self.x = x
            self.y = y
            self.clicks = clicks
            self.mods = mods
        }
    }

    public enum ScrollMomentum: String, Sendable, Equatable { case none, begin, change, end }
    public enum ScrollPhase: String, Sendable, Equatable { case none, begin, change, end, cancel }

    public struct Scroll: Sendable, Equatable {
        /// Pane points, top-left origin.
        public let x: Double
        public let y: Double
        /// `NSEvent.scrollingDeltaX/Y`, sign included: natural-scrolling content-follows-finger convention, so a
        /// `scrollingDeltaY` of -30 (content moves up, page scrolls down) arrives in the page as DOM `deltaY` +30. Do not
        /// flip the sign. Clamped to +-10000.
        public let dx: Double
        public let dy: Double
        public let precise: Bool
        public let momentum: ScrollMomentum
        public let phase: ScrollPhase
        public let mods: UInt8

        public init(x: Double, y: Double, dx: Double = 0, dy: Double = 0, precise: Bool = false,
                    momentum: ScrollMomentum = .none, phase: ScrollPhase = .none, mods: UInt8 = 0) throws {
            try BrowserHostInput.checkCoordinate(x)
            try BrowserHostInput.checkCoordinate(y)
            guard dx.isFinite, dy.isFinite else { throw BrowserHostInputError.notFinite }
            try BrowserHostInput.checkMods(mods)
            let limit = BrowserHostInput.maxScrollDelta
            self.x = x
            self.y = y
            self.dx = min(max(dx, -limit), limit)
            self.dy = min(max(dy, -limit), limit)
            self.precise = precise
            self.momentum = momentum
            self.phase = phase
            self.mods = mods
        }
    }

    public enum MagnifyPhase: String, Sendable, Equatable { case begin, change, end, cancel }

    public struct Magnify: Sendable, Equatable {
        public let x: Double
        public let y: Double
        public let magnification: Double
        public let phase: MagnifyPhase
        public let mods: UInt8

        /// `magnification` is `NSEvent.magnification` (relative change, 0.1 = 10% bigger, negative shrinks). Outside
        /// `minMagnification...maxMagnification` is refused, not clamped (no real event is that large).
        public init(x: Double, y: Double, magnification: Double, phase: MagnifyPhase, mods: UInt8 = 0) throws {
            try BrowserHostInput.checkCoordinate(x)
            try BrowserHostInput.checkCoordinate(y)
            guard magnification.isFinite else { throw BrowserHostInputError.notFinite }
            guard (BrowserHostInput.minMagnification...BrowserHostInput.maxMagnification).contains(magnification) else {
                throw BrowserHostInputError.magnificationOutOfRange
            }
            try BrowserHostInput.checkMods(mods)
            self.x = x
            self.y = y
            self.magnification = magnification
            self.phase = phase
            self.mods = mods
        }
    }

    public struct Text: Sendable, Equatable {
        /// JSON array text of recorded calls (same limits as a key's `calls`; shape host-side).
        public let calls: String

        public init(calls: String) throws {
            try BrowserHostInput.checkCalls(calls)
            self.calls = calls
        }
    }

    /// Host `calls` limits: at most 64 calls (tab.mm `kMaxCalls`), each `s` at most 16 KiB UTF-16 units (`kMaxCallText`,
    /// NSString length), whole JSON text at most `kMaxCalls * (kMaxCallText + 64)` bytes (tab.mm "calls too large";
    /// tighter than the protocol's `kMaxCallsValue` = (11 << 20) / 10).
    public static let maxCalls = 64
    public static let maxCallTextUTF16 = 16 << 10
    public static let maxCallsBytes = maxCalls * (maxCallTextUTF16 + 64)

    /// Canonical wire args, `type` included. Optional fields are omitted at their default; numbers are plain decimal
    /// (no exponent, no leading zeros, shortest round-trip, `-0` -> `0`).
    public func args() -> [String: String] {
        switch self {
        case .key(let k):
            var a: [String: String] = ["type": "key", "phase": k.down ? "down" : "up", "code": String(k.code)]
            if !k.chars.isEmpty { a["chars"] = k.chars }
            if !k.charsIgnoring.isEmpty { a["charsIgnoring"] = k.charsIgnoring }
            if k.mods != 0 { a["mods"] = String(k.mods) }
            if k.isRepeat { a["repeat"] = "true" }
            if let calls = k.calls { a["calls"] = calls }
            return a
        case .mouse(let m):
            var a: [String: String] = ["type": "mouse", "phase": m.phase.rawValue, "x": Self.decimal(m.x), "y": Self.decimal(m.y)]
            if m.button != .left { a["button"] = m.button.rawValue }
            if m.clicks != 1 { a["clicks"] = String(m.clicks) }
            if m.mods != 0 { a["mods"] = String(m.mods) }
            return a
        case .scroll(let s):
            var a: [String: String] = ["type": "scroll", "x": Self.decimal(s.x), "y": Self.decimal(s.y),
                                        "dx": Self.decimal(s.dx), "dy": Self.decimal(s.dy)]
            if s.precise { a["precise"] = "true" }
            if s.momentum != .none { a["momentum"] = s.momentum.rawValue }
            if s.phase != .none { a["phase"] = s.phase.rawValue }
            if s.mods != 0 { a["mods"] = String(s.mods) }
            return a
        case .magnify(let m):
            var a: [String: String] = ["type": "magnify", "phase": m.phase.rawValue, "x": Self.decimal(m.x),
                                        "y": Self.decimal(m.y), "magnification": Self.decimal(m.magnification)]
            if m.mods != 0 { a["mods"] = String(m.mods) }
            return a
        case .text(let t):
            return ["type": "text", "calls": t.calls]
        case .focus(let on):
            return ["type": "focus", "on": on ? "true" : "false"]
        }
    }

    // MARK: validation

    static func checkChars(_ s: String, functionKey: Bool) throws {
        guard s.utf8.count <= maxCharsBytes else { throw BrowserHostInputError.charsTooLong }
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 0x0D && v != 0x09 { throw BrowserHostInputError.charsInvalid }
            if (0x80...0x9F).contains(v) { throw BrowserHostInputError.charsInvalid }
            if (0xF700...0xF8FF).contains(v) && !functionKey { throw BrowserHostInputError.charsInvalid }
        }
    }

    static func checkCalls(_ calls: String) throws {
        guard calls.utf8.count <= maxCallsBytes else { throw BrowserHostInputError.callsTooLong }
        guard let array = try? JSONSerialization.jsonObject(with: Data(calls.utf8)) as? [Any] else { return }
        guard array.count <= maxCalls else { throw BrowserHostInputError.callsTooLong }
        for case let call as [String: Any] in array {
            if let text = call["s"] as? String, text.utf16.count > maxCallTextUTF16 {
                throw BrowserHostInputError.callsTooLong
            }
        }
    }

    static func checkMods(_ mods: UInt8) throws {
        guard mods <= modsMask else { throw BrowserHostInputError.modsOutOfRange(mods) }
    }

    static func checkCoordinate(_ v: Double) throws {
        guard v.isFinite else { throw BrowserHostInputError.notFinite }
        guard v >= 0 else { throw BrowserHostInputError.negativeCoordinate }
        guard decimal(v).utf8.count <= maxArgBytes else { throw BrowserHostInputError.numberTooLong }
    }

    /// Plain decimal text of a finite double, shortest round-trip digits (Swift's `description`), exponent expanded.
    public static func decimal(_ value: Double) -> String {
        if value == 0 { return "0" }
        let text = abs(value).description
        let negative = value < 0
        var mantissa = text
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(text[..<e])
            exponent = Int(text[text.index(after: e)...].replacingOccurrences(of: "+", with: "")) ?? 0
        }
        var intPart = mantissa
        var frac = ""
        if let dot = mantissa.firstIndex(of: ".") {
            intPart = String(mantissa[..<dot])
            frac = String(mantissa[mantissa.index(after: dot)...])
        }
        var digits = intPart + frac
        var pointAt = intPart.count + exponent
        if pointAt < 0 {
            digits = String(repeating: "0", count: -pointAt) + digits
            pointAt = 0
        } else if pointAt > digits.count {
            digits += String(repeating: "0", count: pointAt - digits.count)
        }
        var whole = String(digits.prefix(pointAt))
        var fraction = String(digits.dropFirst(pointAt))
        while whole.hasPrefix("0") { whole.removeFirst() }
        while fraction.hasSuffix("0") { fraction.removeLast() }
        if whole.isEmpty { whole = "0" }
        return (negative ? "-" : "") + whole + (fraction.isEmpty ? "" : "." + fraction)
    }
}

extension BrowserHostInput {
    /// Most fields a `browser.input` args map may carry (a key description has 8).
    public static let maxArgs = 16

    /// The inverse of `args()` (#319: `browser.input` carries canonical args from a viewer). A missing required field, an
    /// unknown one, a value not in its form (numbers: plain decimal as `args()` writes them; integers: digits only; flags
    /// `true`/`false`), or anything the payload inits refuse throws; omitted optional fields take `args()`'s defaults.
    public init(args: [String: String]) throws {
        guard args.count <= Self.maxArgs else { throw BrowserHostInputError.malformed("too many fields") }
        var fields = InputFields(remaining: args)
        switch try fields.take("type") {
        case "key":
            let phase = try fields.take("phase")
            guard phase == "down" || phase == "up" else { throw BrowserHostInputError.malformed("phase") }
            let code = try fields.integer("code", as: UInt16.self)
            let chars = fields.optional("chars") ?? ""
            let charsIgnoring = fields.optional("charsIgnoring") ?? ""
            let mods = try fields.mods()
            let isRepeat = try fields.flag("repeat")
            let calls = fields.optional("calls")
            try fields.finish()
            self = .key(try Key(down: phase == "down", code: code, chars: chars, charsIgnoring: charsIgnoring, mods: mods,
                                isRepeat: isRepeat, calls: calls))
        case "mouse":
            guard let phase = MousePhase(rawValue: try fields.take("phase")) else { throw BrowserHostInputError.malformed("phase") }
            let x = try fields.number("x")
            let y = try fields.number("y")
            let button = try fields.value("button", default: MouseButton.left)
            let clicks = try fields.optionalInteger("clicks", as: Int.self) ?? 1
            let mods = try fields.mods()
            try fields.finish()
            self = .mouse(try Mouse(phase: phase, button: button, x: x, y: y, clicks: clicks, mods: mods))
        case "scroll":
            let x = try fields.number("x")
            let y = try fields.number("y")
            let dx = try fields.number("dx", allowsNegative: true)
            let dy = try fields.number("dy", allowsNegative: true)
            let precise = try fields.flag("precise")
            let momentum = try fields.value("momentum", default: ScrollMomentum.none)
            let phase = try fields.value("phase", default: ScrollPhase.none)
            let mods = try fields.mods()
            try fields.finish()
            self = .scroll(try Scroll(x: x, y: y, dx: dx, dy: dy, precise: precise, momentum: momentum, phase: phase, mods: mods))
        case "magnify":
            guard let phase = MagnifyPhase(rawValue: try fields.take("phase")) else { throw BrowserHostInputError.malformed("phase") }
            let x = try fields.number("x")
            let y = try fields.number("y")
            let magnification = try fields.number("magnification", allowsNegative: true)
            let mods = try fields.mods()
            try fields.finish()
            self = .magnify(try Magnify(x: x, y: y, magnification: magnification, phase: phase, mods: mods))
        case "text":
            let calls = try fields.take("calls")
            try fields.finish()
            self = .text(try Text(calls: calls))
        case "focus":
            let on = try fields.take("on")
            guard on == "true" || on == "false" else { throw BrowserHostInputError.malformed("on") }
            try fields.finish()
            self = .focus(on == "true")
        default:
            throw BrowserHostInputError.malformed("type")
        }
    }
}

/// `BrowserHostInput.init(args:)`'s cursor: every field taken once, leftovers refused.
private struct InputFields {
    var remaining: [String: String]

    mutating func take(_ key: String) throws -> String {
        guard let value = remaining.removeValue(forKey: key) else { throw BrowserHostInputError.malformed(key) }
        return value
    }

    mutating func optional(_ key: String) -> String? { remaining.removeValue(forKey: key) }

    mutating func value<T: RawRepresentable<String>>(_ key: String, default fallback: T) throws -> T {
        guard let raw = optional(key) else { return fallback }
        guard let value = T(rawValue: raw) else { throw BrowserHostInputError.malformed(key) }
        return value
    }

    /// Plain decimal (`-`? digits, optional `.` digits), the form `args()` writes; negatives only where `allowsNegative`
    /// (coordinates are checked by the payload inits too). Non-finite text (`nan`, `inf`, an overflowing exponent) is
    /// `.notFinite`, as for a constructed payload.
    mutating func number(_ key: String, allowsNegative: Bool = false) throws -> Double {
        let text = try take(key)
        guard text.utf8.count <= BrowserHostInput.maxArgBytes else { throw BrowserHostInputError.numberTooLong }
        guard let value = Double(text) else { throw BrowserHostInputError.malformed(key) }
        guard value.isFinite else { throw BrowserHostInputError.notFinite }
        if !allowsNegative, value < 0 { throw BrowserHostInputError.negativeCoordinate }
        guard Self.isPlainDecimal(text) else { throw BrowserHostInputError.malformed(key) }
        return value
    }

    mutating func integer<T: FixedWidthInteger>(_ key: String, as type: T.Type) throws -> T {
        guard let value = Self.digits(try take(key), as: type) else { throw BrowserHostInputError.malformed(key) }
        return value
    }

    mutating func optionalInteger<T: FixedWidthInteger>(_ key: String, as type: T.Type) throws -> T? {
        guard let text = optional(key) else { return nil }
        guard let value = Self.digits(text, as: type) else { throw BrowserHostInputError.malformed(key) }
        return value
    }

    mutating func mods() throws -> UInt8 { try optionalInteger("mods", as: UInt8.self) ?? 0 }

    mutating func flag(_ key: String) throws -> Bool {
        switch optional(key) {
        case nil, "false": false
        case "true": true
        default: throw BrowserHostInputError.malformed(key)
        }
    }

    func finish() throws {
        if let extra = remaining.keys.sorted().first { throw BrowserHostInputError.malformed(Self.shortName(extra)) }
    }

    /// Longest name an error echoes (an unknown field's name is the caller's text, and the error reaches the wire).
    static let maxEchoedNameBytes = 32

    /// `name` cut at a character boundary to at most `maxEchoedNameBytes` UTF-8 bytes, "…" appended when cut.
    static func shortName(_ name: String) -> String {
        guard name.utf8.count > maxEchoedNameBytes else { return name }
        var kept = ""
        for character in name {
            guard kept.utf8.count + character.utf8.count <= maxEchoedNameBytes else { break }
            kept.append(character)
        }
        return kept + "…"
    }

    /// ASCII digits only (no sign, no space), within `T`.
    private static func digits<T: FixedWidthInteger>(_ text: String, as: T.Type) -> T? {
        guard !text.isEmpty, text.utf8.count <= BrowserHostInput.maxArgBytes, text.utf8.allSatisfy(isDigit) else { return nil }
        return T(text)
    }

    private static func isPlainDecimal(_ text: String) -> Bool {
        var bytes = Substring(text).utf8[...]
        if bytes.first == UInt8(ascii: "-") { bytes = bytes.dropFirst() }
        let whole = bytes.prefix(while: isDigit)
        guard !whole.isEmpty else { return false }
        let rest = bytes.dropFirst(whole.count)
        guard let dot = rest.first else { return true }
        let fraction = rest.dropFirst()
        return dot == UInt8(ascii: ".") && !fraction.isEmpty && fraction.allSatisfy(isDigit)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }
}

/// `key.unhandled` payload `{code,chars,mods}`: a ⌘-key the page did not use, from the host NSEvent's keyCode /
/// characters / modifierFlags (host emits it only for allowed key codes). Also the `browser.viewer` `keyUnhandled`
/// payload (#323).
public struct BrowserHostKeyUnhandled: Codable, Hashable, Sendable {
    public let code: UInt16
    public let chars: String
    /// Same mask as the inputs (shift 1, control 2, option 4, command 8; host `ModsFrom`).
    public let mods: UInt8

    public init(code: UInt16, chars: String, mods: UInt8) {
        self.code = code
        self.chars = chars
        self.mods = mods
    }
}

import Foundation
import Testing

@testable import PercolatorProtocol

@Suite("BrowserHostInput", .timeLimit(.minutes(1)))
struct BrowserHostInputTests {
    typealias Input = BrowserHostInput

    // Cross-check with helpers/browser-host/tests/units_tests.cc `TestInputPolicy`: each row's args are accepted by the
    // host parser with the same field values. Rows mirror: key `code 36 chars "\r" mods 9 repeat true`; key U+F700 with
    // code 123 / 126, F1 (122) U+F704; chars 16 'a'; tab/DEL chars on codes 48/51; mouse `x 10.5 y 20 right clicks 2
    // mods 4`; mouse 0,0 defaults; scroll `5,6 dx -3.5 dy 40 precise momentum change phase cancel mods 2`; scroll
    // 1e9 / -1e9 -> +-10000; magnify `change 5,6 magnification -0.5 mods 2`, `begin 10.5,3 0.01`, end/cancel 0, +10,
    // -0.99 (host refuses 10.0001 and -0.9901, `ParseMagnify`). Keep both in sync.
    @Test func hostRowsMatch() throws {
        let rows: [(String, Input, [String: String])] = try [
            ("key return", .key(.init(down: true, code: 36, chars: "\r", mods: 9, isRepeat: true)),
             ["type": "key", "phase": "down", "code": "36", "chars": "\r", "mods": "9", "repeat": "true"]),
            ("key up", .key(.init(down: false, code: 0)), ["type": "key", "phase": "up", "code": "0"]),
            ("key left arrow U+F702", .key(.init(down: true, code: 123, charsIgnoring: "\u{F700}")),
             ["type": "key", "phase": "down", "code": "123", "charsIgnoring": "\u{F700}"]),
            ("key up arrow", .key(.init(down: true, code: 126, chars: "\u{F700}")),
             ["type": "key", "phase": "down", "code": "126", "chars": "\u{F700}"]),
            ("key F1", .key(.init(down: true, code: 122, chars: "\u{F704}")),
             ["type": "key", "phase": "down", "code": "122", "chars": "\u{F704}"]),
            ("key tab / delete chars", .key(.init(down: true, code: 48, chars: "\t")),
             ["type": "key", "phase": "down", "code": "48", "chars": "\t"]),
            ("key DEL char", .key(.init(down: true, code: 51, chars: "\u{7F}")),
             ["type": "key", "phase": "down", "code": "51", "chars": "\u{7F}"]),
            ("key 16 bytes", .key(.init(down: true, code: 0, chars: String(repeating: "a", count: 16))),
             ["type": "key", "phase": "down", "code": "0", "chars": String(repeating: "a", count: 16)]),
            ("key e-acute + emoji (6 bytes)", .key(.init(down: true, code: 0, chars: "\u{E9}\u{1F642}")),
             ["type": "key", "phase": "down", "code": "0", "chars": "\u{E9}\u{1F642}"]),
            ("key calls", .key(.init(down: true, code: 0, calls: "[]")),
             ["type": "key", "phase": "down", "code": "0", "calls": "[]"]),
            ("mouse full", .mouse(.init(phase: .down, button: .right, x: 10.5, y: 20, clicks: 2, mods: 4)),
             ["type": "mouse", "phase": "down", "x": "10.5", "y": "20", "button": "right", "clicks": "2", "mods": "4"]),
            ("mouse defaults", .mouse(.init(phase: .down, x: 0, y: 0)),
             ["type": "mouse", "phase": "down", "x": "0", "y": "0"]),
            ("mouse move/drag/up", .mouse(.init(phase: .drag, button: .other, x: 1, y: 1, clicks: 3)),
             ["type": "mouse", "phase": "drag", "button": "other", "x": "1", "y": "1", "clicks": "3"]),
            ("mouse -0", .mouse(.init(phase: .move, x: -0.0, y: 0)),
             ["type": "mouse", "phase": "move", "x": "0", "y": "0"]),
            ("scroll full", .scroll(.init(x: 5, y: 6, dx: -3.5, dy: 40, precise: true, momentum: .change, phase: .cancel, mods: 2)),
             ["type": "scroll", "x": "5", "y": "6", "dx": "-3.5", "dy": "40", "precise": "true", "momentum": "change",
              "phase": "cancel", "mods": "2"]),
            ("scroll defaults", .scroll(.init(x: 5, y: 6)),
             ["type": "scroll", "x": "5", "y": "6", "dx": "0", "dy": "0"]),
            ("scroll clamp", .scroll(.init(x: 5, y: 6, dx: 1e9, dy: -1e9)),
             ["type": "scroll", "x": "5", "y": "6", "dx": "10000", "dy": "-10000"]),
            ("scroll begin/end", .scroll(.init(x: 1, y: 1, momentum: .end, phase: .begin)),
             ["type": "scroll", "x": "1", "y": "1", "dx": "0", "dy": "0", "momentum": "end", "phase": "begin"]),
            ("magnify full", .magnify(.init(x: 5, y: 6, magnification: -0.5, phase: .change, mods: 2)),
             ["type": "magnify", "phase": "change", "x": "5", "y": "6", "magnification": "-0.5", "mods": "2"]),
            ("magnify begin", .magnify(.init(x: 10.5, y: 3, magnification: 0.01, phase: .begin)),
             ["type": "magnify", "phase": "begin", "x": "10.5", "y": "3", "magnification": "0.01"]),
            ("magnify end", .magnify(.init(x: 1, y: 1, magnification: 0, phase: .end)),
             ["type": "magnify", "phase": "end", "x": "1", "y": "1", "magnification": "0"]),
            ("magnify cancel -0", .magnify(.init(x: 1, y: 1, magnification: -0.0, phase: .cancel)),
             ["type": "magnify", "phase": "cancel", "x": "1", "y": "1", "magnification": "0"]),
            ("magnify +10", .magnify(.init(x: 1, y: 1, magnification: 10, phase: .change)),
             ["type": "magnify", "phase": "change", "x": "1", "y": "1", "magnification": "10"]),
            ("magnify -0.99", .magnify(.init(x: 1, y: 1, magnification: -0.99, phase: .change)),
             ["type": "magnify", "phase": "change", "x": "1", "y": "1", "magnification": "-0.99"]),
        ]
        for (name, input, expected) in rows {
            #expect(input.args() == expected, Comment(rawValue: name))
        }
    }

    @Test func allowedKeyCodesMatchHostTable() {
        for c: UInt16 in [0x00, 0x0C, 0x24, 0x30, 0x31, 0x32, 0x33, 0x35, 0x41, 0x50, 0x5C, 0x73, 0x74, 0x75, 0x77, 0x79,
                          0x7B, 0x7E, 0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F, 0x7C, 0x7D] {
            #expect(Input.isAllowedKeyCode(c), "\(c)")
            #expect(throws: Never.self) { try Input.Key(down: true, code: c) }
        }
        for c: UInt16 in [0x34, 0x3F, 0x40, 0x5D, 0x69, 0x6A, 0x6E, 0x72, 0x7F, 0xFF, 0xFFFF] {
            #expect(!Input.isAllowedKeyCode(c), "\(c)")
            #expect(throws: BrowserHostInputError.keyCodeNotAllowed(c)) { try Input.Key(down: true, code: c) }
        }
    }

    /// #373, = host `units_tests.cc` modifier rows: each modifier key's bit; down iff its bit is in mods; no chars, repeat
    /// or calls.
    @Test func modifierKeysMatchHostRules() throws {
        let bits: [(UInt16, UInt8)] = [(0x36, 8), (0x37, 8), (0x38, 1), (0x39, 16), (0x3A, 4), (0x3B, 2), (0x3C, 1), (0x3D, 4), (0x3E, 2)]
        for (code, bit) in bits {
            #expect(Input.isAllowedKeyCode(code) && Input.modifierBit(code) == bit, "\(code)")
            #expect(throws: Never.self) { try Input.Key(down: true, code: code, mods: bit | 2) }
            #expect(throws: Never.self) { try Input.Key(down: false, code: code, mods: 31 & ~bit) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: true, code: code, mods: 31 & ~bit) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: false, code: code, mods: bit) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: true, code: code, chars: "a", mods: bit) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: true, code: code, charsIgnoring: "a", mods: bit) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: true, code: code, mods: bit, isRepeat: true) }
            #expect(throws: BrowserHostInputError.modifierKeyInvalid) { try Input.Key(down: true, code: code, mods: bit, calls: "[]") }
        }
        for code: UInt16 in [0x00, 0x35, 0x3F, 0x40] { #expect(Input.modifierBit(code) == nil, "\(code)") }
        #expect(try Input(args: ["type": "key", "phase": "down", "code": "56", "mods": "1"])
            == .key(try .init(down: true, code: 0x38, mods: 1)), "the daemon's args path takes them")
    }

    @Test func keyRejections() {
        #expect(throws: BrowserHostInputError.charsTooLong) { try Input.Key(down: true, code: 0, chars: String(repeating: "a", count: 17)) }
        #expect(throws: BrowserHostInputError.charsTooLong) { try Input.Key(down: true, code: 0, charsIgnoring: String(repeating: "a", count: 17)) }
        // 9 x 2-byte scalars = 18 bytes
        #expect(throws: BrowserHostInputError.charsTooLong) { try Input.Key(down: true, code: 0, chars: String(repeating: "\u{E9}", count: 9)) }
        for bad in ["\u{01}", "\u{1B}", "\u{00}", "a\u{00}b", "\u{85}", "\n", "\u{9F}"] {
            #expect(throws: BrowserHostInputError.charsInvalid) { try Input.Key(down: true, code: 0, chars: bad) }
            #expect(throws: BrowserHostInputError.charsInvalid) { try Input.Key(down: true, code: 0, charsIgnoring: bad) }
        }
        // private-use function range only with function-key codes
        #expect(throws: BrowserHostInputError.charsInvalid) { try Input.Key(down: true, code: 0, chars: "\u{F700}") }
        #expect(throws: BrowserHostInputError.charsInvalid) { try Input.Key(down: true, code: 0, charsIgnoring: "\u{F700}") }
        #expect(throws: BrowserHostInputError.charsInvalid) { try Input.Key(down: true, code: 36, chars: "\u{F8FF}") }
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, chars: "\u{F6FF}") }
        #expect(throws: BrowserHostInputError.modsOutOfRange(32)) { try Input.Key(down: true, code: 0, mods: 32) }
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, mods: 31) }
    }

    @Test func mouseRejections() {
        #expect(throws: BrowserHostInputError.clicksOutOfRange(0)) { try Input.Mouse(phase: .down, x: 1, y: 1, clicks: 0) }
        #expect(throws: BrowserHostInputError.clicksOutOfRange(4)) { try Input.Mouse(phase: .down, x: 1, y: 1, clicks: 4) }
        #expect(throws: BrowserHostInputError.modsOutOfRange(32)) { try Input.Mouse(phase: .down, x: 1, y: 1, mods: 32) }
        #expect(throws: Never.self) { try Input.Mouse(phase: .down, x: 1, y: 1, mods: 16) }
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Mouse(phase: .down, x: bad, y: 1) }
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Mouse(phase: .down, x: 1, y: bad) }
        }
        #expect(throws: BrowserHostInputError.negativeCoordinate) { try Input.Mouse(phase: .down, x: -5, y: 1) }
        #expect(throws: BrowserHostInputError.negativeCoordinate) { try Input.Mouse(phase: .down, x: 1, y: -0.001) }
        #expect(throws: BrowserHostInputError.numberTooLong) { try Input.Mouse(phase: .down, x: 1e300, y: 1) }
        #expect(throws: BrowserHostInputError.numberTooLong) { try Input.Mouse(phase: .down, x: 1e-300, y: 1) }
    }

    @Test func scrollRejections() {
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Scroll(x: 1, y: 1, dx: bad) }
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Scroll(x: 1, y: 1, dy: bad) }
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Scroll(x: bad, y: 1) }
        }
        #expect(throws: BrowserHostInputError.negativeCoordinate) { try Input.Scroll(x: -1, y: 1) }
        #expect(throws: BrowserHostInputError.modsOutOfRange(99)) { try Input.Scroll(x: 1, y: 1, mods: 99) }
    }

    @Test func scrollDeltaClampedNotRejected() throws {
        let s = try Input.Scroll(x: 1, y: 1, dx: 1e9, dy: -1e9)
        #expect(s.dx == 10000 && s.dy == -10000)
    }

    @Test func canonicalNumbers() {
        let cases: [(Double, String)] = [
            (0, "0"), (-0.0, "0"), (1, "1"), (10.5, "10.5"), (0.1, "0.1"), (100, "100"), (1e15, "1000000000000000"),
            (1e16, "10000000000000000"), (1.5e20, "150000000000000000000"), (0.00001, "0.00001"),
            (1.25e-7, "0.000000125"), (123456.789, "123456.789"), (-3.5, "-3.5"), (5e-324, "0." + String(repeating: "0", count: 323) + "5"),
        ]
        for (value, text) in cases {
            #expect(Input.decimal(value) == text, "\(value)")
            #expect(Double(Input.decimal(value)) == value || value == 0)
        }
    }

    @Test func callsLimits() throws {
        // Whole JSON text: host tab.mm cap kMaxCalls * (kMaxCallText + 64) bytes, under protocol kMaxCallsValue.
        #expect(Input.maxCallsBytes == 64 * ((16 << 10) + 64))
        #expect(Input.maxCallsBytes <= (11 << 20) / 10)
        let pad = String(repeating: " ", count: Input.maxCallsBytes - 2)
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, calls: "[" + pad + "]") }
        #expect(throws: BrowserHostInputError.callsTooLong) { try Input.Key(down: true, code: 0, calls: "[" + pad + " ]") }
        // Per call text: 16 KiB UTF-16 units (NSString length).
        func insert(_ s: String) -> String { #"{"op":"insert","s":""# + s + #""}"# }
        let maxText = String(repeating: "a", count: Input.maxCallTextUTF16)
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, calls: "[" + insert(maxText) + "]") }
        #expect(throws: BrowserHostInputError.callsTooLong) {
            try Input.Key(down: true, code: 0, calls: "[" + insert(maxText + "a") + "]")
        }
        // An emoji is 2 UTF-16 units: 8192 of them fit, 8193 do not.
        let emoji = String(repeating: "\u{1F600}", count: Input.maxCallTextUTF16 / 2)
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, calls: "[" + insert(emoji) + "]") }
        #expect(throws: BrowserHostInputError.callsTooLong) {
            try Input.Key(down: true, code: 0, calls: "[" + insert(emoji + "\u{1F600}") + "]")
        }
        // Call count: 64.
        let unmark = #"{"op":"unmark"}"#
        let sixtyFour = "[" + Array(repeating: unmark, count: Input.maxCalls).joined(separator: ",") + "]"
        let sixtyFive = "[" + Array(repeating: unmark, count: Input.maxCalls + 1).joined(separator: ",") + "]"
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, calls: sixtyFour) }
        #expect(throws: BrowserHostInputError.callsTooLong) { try Input.Key(down: true, code: 0, calls: sixtyFive) }
        // Shape is the host's: a non-array passes here (host answers invalidRequest).
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, calls: "{}") }
    }

    // MARK: args parsing (#319: browser.input carries canonical args)

    @Test func parsingCanonicalArgsGivesTheSameInputBack() throws {
        let inputs: [BrowserHostInput] = [
            .key(try .init(down: true, code: 0, chars: "a", charsIgnoring: "a", mods: 8, isRepeat: true)),
            .key(try .init(down: false, code: 36)),
            .key(try .init(down: true, code: 0x7A, chars: "\u{F704}", calls: #"[{"op":"insert","s":"a"}]"#)),
            .mouse(try .init(phase: .down, button: .right, x: 10.5, y: 3, clicks: 2, mods: 1)),
            .mouse(try .init(phase: .drag, button: .other, x: 0.000001, y: 123456789.25, clicks: 3, mods: 15)),
            .mouse(try .init(phase: .move, x: 0, y: 0)),
            .scroll(try .init(x: 1, y: 2, dx: -30, dy: 12.25, precise: true, momentum: .begin, phase: .change, mods: 4)),
            .scroll(try .init(x: 1, y: 2, momentum: .end, phase: .cancel)),
            .scroll(try .init(x: 1, y: 2)),
            .text(try .init(calls: #"[{"op":"insert","s":"é","r":[-1,0]}]"#)),
            .text(try .init(calls: "[]")),
            .focus(true),
            .focus(false),
        ]
        for input in inputs { #expect(try BrowserHostInput(args: input.args()) == input, "\(input.args())") }
    }

    /// Explicit defaults and `false` flags parse like omitted ones (only the canonical form is produced by `args()`).
    @Test func explicitDefaultsParse() throws {
        let mouse = try BrowserHostInput(args: ["type": "mouse", "phase": "up", "x": "1", "y": "2", "button": "left",
                                                "clicks": "1", "mods": "0"])
        #expect(mouse == .mouse(try .init(phase: .up, x: 1, y: 2)))
        let scroll = try BrowserHostInput(args: ["type": "scroll", "x": "1", "y": "2", "dx": "0", "dy": "0", "precise": "false",
                                                 "momentum": "none", "phase": "none"])
        #expect(scroll == .scroll(try .init(x: 1, y: 2)))
        // Scroll deltas clamp like the payload init.
        let big = try BrowserHostInput(args: ["type": "scroll", "x": "1", "y": "2", "dx": "-99999", "dy": "99999"])
        #expect(big == .scroll(try .init(x: 1, y: 2, dx: -10000, dy: 10000)))
    }

    @Test func hostileArgsAreRefused() {
        let mouse = ["type": "mouse", "phase": "down", "y": "2"]
        let refused: [([String: String], BrowserHostInputError)] = [
            ([:], .malformed("type")),
            (["type": "touch"], .malformed("type")),
            (["type": "Mouse", "phase": "down", "x": "1", "y": "2"], .malformed("type")),
            (["type": "mouse", "phase": "down", "x": "1"], .malformed("y")),
            (["type": "mouse", "x": "1", "y": "2"], .malformed("phase")),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "extra": "1"], .malformed("extra")),
            (["type": "mouse", "phase": "hover", "x": "1", "y": "2"], .malformed("phase")),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "button": "middle"], .malformed("button")),
            (["type": "mouse", "phase": "down", "x": "nan", "y": "2"], .notFinite),
            (["type": "mouse", "phase": "down", "x": "inf", "y": "2"], .notFinite),
            (["type": "mouse", "phase": "down", "x": "1e999", "y": "2"], .notFinite),
            (["type": "mouse", "phase": "down", "x": "-1", "y": "2"], .negativeCoordinate),
            (["type": "mouse", "phase": "down", "x": String(repeating: "1", count: 65), "y": "2"], .numberTooLong),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "clicks": "4"], .clicksOutOfRange(4)),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "clicks": "0"], .clicksOutOfRange(0)),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "mods": "32"], .modsOutOfRange(32)),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "mods": "x"], .malformed("mods")),
            (["type": "mouse", "phase": "down", "x": "1", "y": "2", "mods": "300"], .malformed("mods")),
            (["type": "key", "phase": "down", "code": "60"], .modifierKeyInvalid), (["type": "key", "phase": "down", "code": "63"], .keyCodeNotAllowed(63)),
            (["type": "key", "phase": "press", "code": "0"], .malformed("phase")),
            (["type": "key", "phase": "down"], .malformed("code")),
            (["type": "key", "phase": "down", "code": "65536"], .malformed("code")),
            (["type": "key", "phase": "down", "code": "0", "repeat": "yes"], .malformed("repeat")),
            (["type": "key", "phase": "down", "code": "0", "repeat": "TRUE"], .malformed("repeat")),
            (["type": "key", "phase": "down", "code": "0", "chars": "\u{1B}"], .charsInvalid),
            (["type": "key", "phase": "down", "code": "0", "chars": String(repeating: "a", count: 17)], .charsTooLong),
            (["type": "key", "phase": "down", "code": "0", "x": "1"], .malformed("x")),
            (["type": "scroll", "x": "1", "y": "2", "dx": "0"], .malformed("dy")),
            (["type": "scroll", "x": "1", "y": "2", "dx": "0", "dy": "nan"], .notFinite),
            (["type": "scroll", "x": "1", "y": "2", "dx": "0", "dy": "0", "momentum": "cancel"], .malformed("momentum")),
            (["type": "scroll", "x": "1", "y": "2", "dx": "0", "dy": "0", "phase": "down"], .malformed("phase")),
            (["type": "scroll", "x": "1", "y": "2", "dx": "0", "dy": "0", "button": "left"], .malformed("button")),
        ]
        for (args, error) in refused {
            #expect(throws: error, "\(args)") { try BrowserHostInput(args: args) }
        }
        // Only plain decimal: no sign, exponent, hex, whitespace or empty text (args() never makes one).
        for bad in ["+1", "1e2", "0x10", " 1", "1 ", "", ".5", "1.", "--1", "1_0", "١"] {
            var args = mouse
            args["x"] = bad
            #expect(throws: BrowserHostInputError.malformed("x"), "\(bad)") { try BrowserHostInput(args: args) }
        }
        for bad in ["+1", "-0", "1.0", " 1", "", "0x1", "1e1"] {
            #expect(throws: BrowserHostInputError.malformed("code"), "\(bad)") {
                try BrowserHostInput(args: ["type": "key", "phase": "down", "code": bad])
            }
            #expect(throws: BrowserHostInputError.malformed("clicks"), "\(bad)") {
                try BrowserHostInput(args: ["type": "mouse", "phase": "down", "x": "1", "y": "2", "clicks": bad])
            }
        }
        let tooMany = Dictionary(uniqueKeysWithValues: (0..<17).map { ("k\($0)", "v") })
        #expect(throws: BrowserHostInputError.malformed("too many fields")) { try BrowserHostInput(args: tooMany) }
        // At the cap, an unknown field is named.
        var atCap = ["type": "key", "phase": "down", "code": "0"]
        for i in 0..<13 { atCap["k\(i)"] = "v" }
        #expect(atCap.count == BrowserHostInput.maxArgs)
        #expect(throws: BrowserHostInputError.malformed("k0")) { try BrowserHostInput(args: atCap) }
    }

    /// An unknown field's name is the caller's text and reaches the wire error: echoed cut to 32 bytes, at a character
    /// boundary.
    @Test func anUnknownFieldNameIsEchoedShort() {
        let key = ["type": "key", "phase": "down", "code": "0"]
        var args = key
        args[String(repeating: "é", count: 100)] = "v"
        #expect(throws: BrowserHostInputError.malformed(String(repeating: "é", count: 16) + "…")) { try BrowserHostInput(args: args) }
        args = key
        args[String(repeating: "a", count: 31) + "é"] = "v" // 33 bytes: the "é" doesn't fit
        #expect(throws: BrowserHostInputError.malformed(String(repeating: "a", count: 31) + "…")) { try BrowserHostInput(args: args) }
        args = key
        args[String(repeating: "a", count: 32)] = "v"
        #expect(throws: BrowserHostInputError.malformed(String(repeating: "a", count: 32))) { try BrowserHostInput(args: args) }
    }

    // MARK: text / focus (#323)

    @Test func textAndFocusHaveCanonicalArgs() throws {
        #expect(try BrowserHostInput.text(.init(calls: "[]")).args() == ["type": "text", "calls": "[]"])
        #expect(BrowserHostInput.focus(true).args() == ["type": "focus", "on": "true"])
        #expect(BrowserHostInput.focus(false).args() == ["type": "focus", "on": "false"])
        #expect(try BrowserHostInput.focus(true).isFocus && !BrowserHostInput.text(.init(calls: "[]")).isFocus)
    }

    /// `text` calls take the key calls' limits (64 calls, 16 Ki UTF-16 units each, whole text <= maxCallsBytes).
    @Test func textCallsTakeTheKeyLimits() throws {
        let unmark = #"{"op":"unmark"}"#
        let sixtyFive = "[" + Array(repeating: unmark, count: Input.maxCalls + 1).joined(separator: ",") + "]"
        #expect(throws: BrowserHostInputError.callsTooLong) { try Input.Text(calls: sixtyFive) }
        let long = String(repeating: "a", count: Input.maxCallTextUTF16 + 1)
        #expect(throws: BrowserHostInputError.callsTooLong) { try Input.Text(calls: #"[{"op":"insert","s":""# + long + #""}]"#) }
        let pad = String(repeating: " ", count: Input.maxCallsBytes - 1)
        #expect(throws: BrowserHostInputError.callsTooLong) { try Input.Text(calls: "[" + pad + "]") }
        #expect(throws: BrowserHostInputError.callsTooLong) {
            try BrowserHostInput(args: ["type": "text", "calls": sixtyFive])
        }
        // Each limit itself is accepted.
        let sixtyFour = "[" + Array(repeating: unmark, count: Input.maxCalls).joined(separator: ",") + "]"
        #expect((try? Input.Text(calls: sixtyFour)) != nil)
        #expect((try? BrowserHostInput(args: ["type": "text", "calls": sixtyFour])) != nil)
        let atLimit = String(repeating: "a", count: Input.maxCallTextUTF16)
        #expect((try? Input.Text(calls: #"[{"op":"insert","s":""# + atLimit + #""}]"#)) != nil)
        let exact = "[" + String(repeating: " ", count: Input.maxCallsBytes - 2) + "]"
        #expect(exact.utf8.count == Input.maxCallsBytes)
        #expect((try? Input.Text(calls: exact)) != nil)
    }

    @Test func hostileTextAndFocusArgsAreRefused() {
        let refused: [([String: String], BrowserHostInputError)] = [
            (["type": "text"], .malformed("calls")),
            (["type": "text", "calls": "[]", "on": "true"], .malformed("on")),
            (["type": "focus"], .malformed("on")),
            (["type": "focus", "on": "yes"], .malformed("on")),
            (["type": "focus", "on": "TRUE"], .malformed("on")),
            (["type": "focus", "on": "true", "calls": "[]"], .malformed("calls")),
            (["type": "Focus", "on": "true"], .malformed("type")),
        ]
        for (args, error) in refused {
            #expect(throws: error, "\(args)") { try BrowserHostInput(args: args) }
        }
    }

    @Test func keyUnhandledCodes() throws {
        let key = BrowserHostKeyUnhandled(code: 12, chars: "q", mods: 8)
        let text = String(decoding: try PercolatorJSON.encoder().encode(key), as: UTF8.self)
        #expect(text == #"{"chars":"q","code":12,"mods":8}"#)
        #expect(try PercolatorJSON.decoder().decode(BrowserHostKeyUnhandled.self, from: Data(text.utf8)) == key)
    }
}

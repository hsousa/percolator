import Foundation
import Testing

@testable import PercolatorCore

@Suite("BrowserHostInput")
struct BrowserHostInputTests {
    typealias Input = BrowserHostInput

    // Cross-check with helpers/browser-host/tests/units_tests.cc `TestInputPolicy`: each row's args are accepted by the
    // host parser with the same field values. Rows mirror: key `code 36 chars "\r" mods 9 repeat true`; key U+F700 with
    // code 123 / 126, F1 (122) U+F704; chars 16 'a'; tab/DEL chars on codes 48/51; mouse `x 10.5 y 20 right clicks 2
    // mods 4`; mouse 0,0 defaults; scroll `5,6 dx -3.5 dy 40 precise momentum change phase cancel mods 2`; scroll
    // 1e9 / -1e9 -> +-10000. Keep both in sync.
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
        for c: UInt16 in [0x34, 0x36, 0x37, 0x3F, 0x40, 0x5D, 0x69, 0x6A, 0x6E, 0x72, 0x7F, 0xFF, 0xFFFF] {
            #expect(!Input.isAllowedKeyCode(c), "\(c)")
            #expect(throws: BrowserHostInputError.keyCodeNotAllowed(c)) { try Input.Key(down: true, code: c) }
        }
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
        #expect(throws: BrowserHostInputError.modsOutOfRange(16)) { try Input.Key(down: true, code: 0, mods: 16) }
        #expect(throws: Never.self) { try Input.Key(down: true, code: 0, mods: 15) }
    }

    @Test func mouseRejections() {
        #expect(throws: BrowserHostInputError.clicksOutOfRange(0)) { try Input.Mouse(phase: .down, x: 1, y: 1, clicks: 0) }
        #expect(throws: BrowserHostInputError.clicksOutOfRange(4)) { try Input.Mouse(phase: .down, x: 1, y: 1, clicks: 4) }
        #expect(throws: BrowserHostInputError.modsOutOfRange(16)) { try Input.Mouse(phase: .down, x: 1, y: 1, mods: 16) }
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

    @Test func requestBuilder() throws {
        let r = BrowserHostRequest.input(id: 7, tab: "t1", .mouse(try .init(phase: .up, x: 1, y: 2)))
        #expect(r.id == 7 && r.op == "input" && r.tab == "t1")
        #expect(r.args == ["type": "mouse", "phase": "up", "x": "1", "y": "2"])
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

    @Test func keyUnhandledDecodes() throws {
        let ok = BrowserHostEvent(event: "key.unhandled", tab: "t", data: ["code": "6", "chars": "z", "mods": "8"])
        #expect(BrowserHostKeyUnhandled(event: ok) == BrowserHostKeyUnhandled(code: 6, chars: "z", mods: 8))
        let empty = BrowserHostEvent(event: "key.unhandled", data: ["code": "0", "chars": "", "mods": "0"])
        #expect(BrowserHostKeyUnhandled(event: empty)?.chars == "")
        for missing in ["code", "chars", "mods"] {
            var data = ["code": "6", "chars": "z", "mods": "8"]
            data[missing] = nil
            #expect(BrowserHostKeyUnhandled(event: BrowserHostEvent(event: "key.unhandled", data: data)) == nil, Comment(rawValue: missing))
        }
        for bad in ["x", "", "-1", "1.5", " 1", "65536", "+1"] {
            let e = BrowserHostEvent(event: "key.unhandled", data: ["code": bad, "chars": "z", "mods": "8"])
            #expect(BrowserHostKeyUnhandled(event: e) == nil, Comment(rawValue: bad))
        }
        let badMods = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": "abc"])
        #expect(BrowserHostKeyUnhandled(event: badMods) == nil)
        let allMods = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": "15"])
        #expect(BrowserHostKeyUnhandled(event: allMods)?.mods == Input.modsMask)
        for over in ["16", "256", "1048576"] {
            let e = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": over])
            #expect(BrowserHostKeyUnhandled(event: e) == nil, Comment(rawValue: over))
        }
        #expect(BrowserHostKeyUnhandled(event: BrowserHostEvent(event: "title", data: ["code": "6", "chars": "z", "mods": "8"])) == nil)
    }
}

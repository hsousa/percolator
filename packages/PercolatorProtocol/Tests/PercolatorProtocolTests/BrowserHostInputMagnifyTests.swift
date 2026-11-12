import Foundation
import Testing

@testable import PercolatorProtocol

@Suite("BrowserHostInput magnify", .timeLimit(.minutes(1)))
struct BrowserHostInputMagnifyTests {
    typealias Input = BrowserHostInput

    @Test func canonicalArgs() throws {
        let full = Input.magnify(try .init(x: 10.5, y: 3, magnification: -0.25, phase: .change, mods: 8))
        #expect(full.args() == ["type": "magnify", "phase": "change", "x": "10.5", "y": "3", "magnification": "-0.25", "mods": "8"])
        let plain = Input.magnify(try .init(x: 0, y: 0, magnification: 0.01, phase: .begin))
        #expect(plain.args() == ["type": "magnify", "phase": "begin", "x": "0", "y": "0", "magnification": "0.01"])
        let negativeZero = Input.magnify(try .init(x: 1, y: 2, magnification: -0.0, phase: .end))
        #expect(negativeZero.args()["magnification"] == "0")
    }

    @Test func roundTrip() throws {
        for phase in [Input.MagnifyPhase.begin, .change, .end, .cancel] {
            for mods: UInt8 in [0, 1, 15] {
                let input = Input.magnify(try .init(x: 123.5, y: 7, magnification: 0.123456, phase: phase, mods: mods))
                #expect(try Input(args: input.args()) == input)
            }
        }
        let neg = Input.magnify(try .init(x: 1, y: 2, magnification: -0.75, phase: .change))
        #expect(try Input(args: neg.args()) == neg)
    }

    @Test func phaseRawValues() {
        #expect(Input.MagnifyPhase(rawValue: "begin") == .begin)
        #expect(Input.MagnifyPhase(rawValue: "change") == .change)
        #expect(Input.MagnifyPhase(rawValue: "end") == .end)
        #expect(Input.MagnifyPhase(rawValue: "cancel") == .cancel)
        #expect(Input.MagnifyPhase(rawValue: "none") == nil)
        #expect(Input.MagnifyPhase(rawValue: "Begin") == nil)
    }

    @Test func magnificationBoundary() throws {
        // Chromium applies factor 1 + m: m <= -1 would be a zero/negative zoom factor (host `kMinMagnification`).
        #expect(Input.minMagnification == -0.99 && Input.maxMagnification == 10)
        for ok in [10, -0.99, 0, -0.5] {
            #expect(throws: Never.self) { try Input.Magnify(x: 1, y: 1, magnification: ok, phase: .change) }
        }
        for bad in [10.0001, -0.9901, -1, -10, -10.0001] {
            #expect(throws: BrowserHostInputError.magnificationOutOfRange, "\(bad)") {
                try Input.Magnify(x: 1, y: 1, magnification: bad, phase: .change)
            }
        }
        let base = ["type": "magnify", "phase": "change", "x": "1", "y": "2"]
        #expect(try Input(args: base.merging(["magnification": "10"]) { $1 }) == .magnify(try .init(x: 1, y: 2, magnification: 10, phase: .change)))
        #expect(try Input(args: base.merging(["magnification": "-0.99"]) { $1 }) == .magnify(try .init(x: 1, y: 2, magnification: -0.99, phase: .change)))
        for bad in ["10.0001", "-0.9901", "-1", "-10", "-11"] {
            #expect(throws: BrowserHostInputError.magnificationOutOfRange, "\(bad)") { try Input(args: base.merging(["magnification": bad]) { $1 }) }
        }
    }

    @Test func constructionRejections() {
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Magnify(x: 1, y: 1, magnification: bad, phase: .change) }
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Magnify(x: bad, y: 1, magnification: 0.1, phase: .change) }
            #expect(throws: BrowserHostInputError.notFinite) { try Input.Magnify(x: 1, y: bad, magnification: 0.1, phase: .change) }
        }
        #expect(throws: BrowserHostInputError.negativeCoordinate) { try Input.Magnify(x: -1, y: 1, magnification: 0.1, phase: .begin) }
        #expect(throws: BrowserHostInputError.negativeCoordinate) { try Input.Magnify(x: 1, y: -0.001, magnification: 0.1, phase: .begin) }
        #expect(throws: BrowserHostInputError.numberTooLong) { try Input.Magnify(x: 1e300, y: 1, magnification: 0.1, phase: .begin) }
        #expect(throws: BrowserHostInputError.modsOutOfRange(32)) { try Input.Magnify(x: 1, y: 1, magnification: 0.1, phase: .begin, mods: 32) }
    }

    @Test func hostileArgsAreRefused() {
        let ok = ["type": "magnify", "phase": "change", "x": "1", "y": "2", "magnification": "0.1"]
        func without(_ key: String) -> [String: String] { ok.filter { $0.key != key } }
        func with(_ key: String, _ value: String) -> [String: String] { ok.merging([key: value]) { $1 } }
        let refused: [([String: String], BrowserHostInputError)] = [
            (without("phase"), .malformed("phase")),
            (without("x"), .malformed("x")),
            (without("y"), .malformed("y")),
            (without("magnification"), .malformed("magnification")),
            (with("phase", "none"), .malformed("phase")),
            (with("phase", "Begin"), .malformed("phase")),
            (with("phase", ""), .malformed("phase")),
            (with("extra", "1"), .malformed("extra")),
            (with("dx", "1"), .malformed("dx")),
            (with("precise", "true"), .malformed("precise")),
            (with("magnification", "nan"), .notFinite),
            (with("magnification", "inf"), .notFinite),
            (with("magnification", "1e999"), .notFinite),
            (with("magnification", "11"), .magnificationOutOfRange),
            (with("magnification", "abc"), .malformed("magnification")),
            (with("magnification", "+1"), .malformed("magnification")),
            (with("magnification", "1e-1"), .malformed("magnification")),
            (with("magnification", ""), .malformed("magnification")),
            (with("magnification", String(repeating: "1", count: 65)), .numberTooLong),
            (with("x", "-1"), .negativeCoordinate),
            (with("x", "nan"), .notFinite),
            (with("y", "inf"), .notFinite),
            (with("x", String(repeating: "1", count: 65)), .numberTooLong),
            (with("x", "1e2"), .malformed("x")),
            (with("mods", "32"), .modsOutOfRange(32)),
            (with("mods", "x"), .malformed("mods")),
            (with("mods", "-1"), .malformed("mods")),
        ]
        for (args, error) in refused {
            #expect(throws: error, "\(args)") { try BrowserHostInput(args: args) }
        }
    }

    @Test func explicitModsZeroAndArgCountLimit() throws {
        let args = ["type": "magnify", "phase": "end", "x": "1", "y": "2", "magnification": "0", "mods": "0"]
        #expect(try Input(args: args) == .magnify(try .init(x: 1, y: 2, magnification: 0, phase: .end)))
        #expect(args.count <= Input.maxArgs)
        var padded = args
        for i in 0..<(Input.maxArgs - args.count) { padded["k\(i)"] = "v" }
        #expect(padded.count == Input.maxArgs)
        #expect(throws: BrowserHostInputError.malformed("k0")) { try Input(args: padded) }
        padded["more"] = "v"
        #expect(throws: BrowserHostInputError.malformed("too many fields")) { try Input(args: padded) }
        #expect(!Input.magnify(try .init(x: 1, y: 1, magnification: 0.1, phase: .begin)).isFocus)
    }
}

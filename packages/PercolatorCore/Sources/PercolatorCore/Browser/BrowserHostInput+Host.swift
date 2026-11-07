import Foundation
import PercolatorProtocol

extension BrowserHostRequest {
    /// `input` op for a validated description. `id` is overwritten by the client when sending.
    public static func input(id: Int = 0, tab: String, _ input: BrowserHostInput) -> BrowserHostRequest {
        var request = BrowserHostRequest(op: BrowserHostOp.input, tab: tab, args: input.args())
        request.id = id
        return request
    }
}

extension BrowserHostKeyUnhandled {
    /// `nil` = not a `key.unhandled` event, a field missing, or a number that is not plain decimal digits.
    public init?(event: BrowserHostEvent) {
        guard event.event == BrowserHostEventName.keyUnhandled,
              let rawCode = event.data["code"], let rawMods = event.data["mods"], let chars = event.data["chars"],
              Self.isDigits(rawCode), Self.isDigits(rawMods),
              let code = UInt16(rawCode), let mods = UInt8(rawMods), mods <= BrowserHostInput.modsMask else { return nil }
        self.init(code: code, chars: chars, mods: mods)
    }

    private static func isDigits(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}

extension BrowserViewerKind {
    /// Largest |coordinate| a caret rect may carry (host `kMaxScreenCoord`).
    static let maxCoordinate = 1_000_000.0

    /// The viewer event for a host `cursor{type}`, `text{sel,marked,rect}` or `key.unhandled{code,chars,mods}` (#323);
    /// nil for any other event or a malformed payload (dropped, never forwarded).
    init?(hostEvent event: BrowserHostEvent) {
        switch event.event {
        case BrowserHostEventName.cursor:
            guard let raw = event.data["type"], (1...3).contains(raw.utf8.count), raw.utf8.allSatisfy(Self.isDigit),
                  let type = Int(raw), type <= 255 else { return nil }
            self = .cursor(type)
        case BrowserHostEventName.text:
            guard let sel = Self.range(event.data["sel"]), let marked = Self.range(event.data["marked"]),
                  let rect = Self.numbers(event.data["rect"]), rect[2] >= 0, rect[3] >= 0 else { return nil }
            self = .caret(BrowserCaret(x: rect[0], y: rect[1], w: rect[2], h: rect[3], sel: sel.range, marked: marked.range))
        case BrowserHostEventName.keyUnhandled:
            guard let key = BrowserHostKeyUnhandled(event: event), key.chars.utf8.count <= BrowserHostInput.maxCharsBytes else { return nil }
            self = .keyUnhandled(key)
        default:
            return nil
        }
    }

    /// A parsed host range: `range` nil = none (`-1,…`). nil result = malformed.
    private struct ParsedRange { let range: BrowserTextRange? }

    /// `"loc,len"`: loc digits or `-1`, len digits, each <= Int32.max.
    private static func range(_ text: String?) -> ParsedRange? {
        guard let text, text.utf8.count <= 32 else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let length = digits(parts[1]) else { return nil }
        if parts[0] == "-1" { return ParsedRange(range: nil) }
        guard let location = digits(parts[0]) else { return nil }
        return ParsedRange(range: BrowserTextRange(location: location, length: length))
    }

    private static func digits(_ text: Substring) -> Int? {
        guard (1...10).contains(text.utf8.count), text.utf8.allSatisfy(isDigit), let value = Int(text), value <= Int(Int32.max) else { return nil }
        return value
    }

    /// `"x,y,w,h"` (host `%.15g`): 4 finite numbers, |v| <= `maxCoordinate`.
    private static func numbers(_ text: String?) -> [Double]? {
        guard let text, text.utf8.count <= 4 * 64 + 3 else { return nil }
        let values = text.split(separator: ",", omittingEmptySubsequences: false).compactMap { Double($0) }
        guard values.count == 4, values.allSatisfy({ $0.isFinite && abs($0) <= maxCoordinate }) else { return nil }
        return values
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
}

import Foundation
import PercolatorClient

/// Adapter between the composer's model string (attachment tokens as text: `[Image #n]`, `[File #n]`) and the display string
/// of the chip field (each token = one U+FFFC). Pure, AppKit-free; all offsets are UTF-16. Tokens are what
/// `ComposerAttachments.tokenRegex` matches (one rule with the send side); each keeps its text verbatim (`[File #007]`).
///
/// A literal U+FFFC in the model text is stripped from `display` (the field reserves it for chips, so a stray one would be
/// read back as a token); `model(display:tokens:)` of that display therefore differs from the model by those characters only.
public struct ComposerTokenText: Sendable, Equatable {
    public static let marker: Character = "\u{FFFC}"
    private static let markerScalar: Unicode.Scalar = "\u{FFFC}"

    public struct Token: Sendable, Equatable {
        /// The token's value (`[File #007]` is 7, as `ComposerAttachments.numbers(in:)` reads it).
        public let number: Int
        public let isImage: Bool
        /// The token's text as written (`[File #007]` stays so: the round trip is the identity), `[Image #n]` / `[File #n]`
        /// by default.
        public let modelText: String

        public init(number: Int, isImage: Bool, modelText: String? = nil) {
            self.number = number
            self.isImage = isImage
            self.modelText = modelText ?? "[\(isImage ? "Image" : "File") #\(number)]"
        }
    }

    /// One place where model and display differ: a token (model `modelLength` -> 1 display char) or a stripped literal marker (-> 0).
    private struct Edit: Sendable, Equatable {
        var modelLocation: Int
        var modelLength: Int
        var displayLocation: Int
        var displayLength: Int
        var shrink: Int { modelLength - displayLength }
    }

    public let display: String
    /// In display order.
    public let tokens: [Token]
    private let edits: [Edit]

    public init(model: String) {
        var display = ""
        var tokens: [Token] = []
        var edits: [Edit] = []
        var displayLength = 0
        var cursor = model.startIndex

        func appendPlain(upTo end: String.Index) {
            var segmentStart = cursor
            var index = cursor
            while index < end {
                let next = model.unicodeScalars.index(after: index)
                if model.unicodeScalars[index] == "\u{FFFC}" {
                    // Per scalar: a marker can sit inside a grapheme cluster.
                    let plain = model[segmentStart..<index]
                    display += plain
                    displayLength += plain.utf16.count
                    edits.append(Edit(
                        modelLocation: model.utf16.distance(from: model.startIndex, to: index),
                        modelLength: 1, displayLocation: displayLength, displayLength: 0))
                    segmentStart = next
                }
                index = next
            }
            let plain = model[segmentStart..<end]
            display += plain
            displayLength += plain.utf16.count
        }

        for match in model.matches(of: ComposerAttachments.tokenRegex) {
            guard let number = Int(match.output.2) else { continue }
            appendPlain(upTo: match.range.lowerBound)
            tokens.append(Token(number: number, isImage: match.output.1 == "Image", modelText: String(match.output.0)))
            edits.append(Edit(
                modelLocation: model.utf16.distance(from: model.startIndex, to: match.range.lowerBound),
                modelLength: model.utf16.distance(from: match.range.lowerBound, to: match.range.upperBound),
                displayLocation: displayLength, displayLength: 1))
            display.append(Self.marker)
            displayLength += 1
            cursor = match.range.upperBound
        }
        appendPlain(upTo: model.endIndex)
        self.display = display
        self.tokens = tokens
        self.edits = edits
    }

    /// The adapter of a display string whose markers carry `tokens` in order (the chip field's storage, which may hold text
    /// `init(model:)` would read differently, e.g. a literal token restored by undo). Offsets map exactly as in the field;
    /// a surplus marker stands for no model text, surplus tokens are dropped.
    public init(display: String, tokens: [Token]) {
        var used: [Token] = []
        var edits: [Edit] = []
        var modelLocation = 0
        var displayLocation = 0
        for scalar in display.unicodeScalars {
            let width = scalar.utf16.count
            if scalar == Self.markerScalar {
                var modelLength = 0
                if used.count < tokens.count {
                    let token = tokens[used.count]
                    used.append(token)
                    modelLength = token.modelText.utf16.count
                }
                edits.append(Edit(modelLocation: modelLocation, modelLength: modelLength, displayLocation: displayLocation, displayLength: 1))
                modelLocation += modelLength
            } else {
                modelLocation += width
            }
            displayLocation += width
        }
        self.display = display
        self.tokens = used
        self.edits = edits
    }

    /// The model text for a display string and the ordered tokens of its U+FFFC characters (the n-th marker takes the n-th
    /// token). A surplus marker is dropped; surplus tokens are ignored.
    public static func model(display: String, tokens: [Token]) -> String {
        var out = ""
        var next = 0
        // Per scalar, like `init`: a chip followed by a combining mark or variation selector forms one grapheme with it.
        for scalar in display.unicodeScalars {
            if scalar == Self.markerScalar {
                if next < tokens.count {
                    out += tokens[next].modelText
                    next += 1
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Model offset -> display offset. Inside a token it snaps to the token's start. All offset functions need in-bounds offsets
    /// (callers pass valid ones); an empty range never expands to a chip.
    public func displayOffset(forModelOffset offset: Int) -> Int {
        var result = offset
        for edit in edits {
            if edit.modelLocation + edit.modelLength <= offset {
                result -= edit.shrink
            } else if edit.modelLocation < offset {
                return edit.displayLocation
            } else {
                break
            }
        }
        return result
    }

    /// Display offset -> model offset (an offset after a chip lands after its whole token text).
    public func modelOffset(forDisplayOffset offset: Int) -> Int {
        var result = offset
        for edit in edits where edit.displayLocation + edit.displayLength <= offset { result += edit.shrink }
        return result
    }

    /// The display range of a model range: the start snaps down to a chip it falls inside, the end up past it. An empty range
    /// (a caret) stays empty at the snapped start.
    public func displayRange(forModel range: Range<Int>) -> Range<Int> {
        let start = displayOffset(forModelOffset: range.lowerBound)
        guard !range.isEmpty else { return start..<start }
        var end = displayOffset(forModelOffset: range.upperBound)
        if let edit = edits.first(where: { $0.modelLocation < range.upperBound && range.upperBound < $0.modelLocation + $0.modelLength }) {
            end = edit.displayLocation + edit.displayLength
        }
        return start..<max(start, end)
    }

    public func modelRange(forDisplay range: Range<Int>) -> Range<Int> {
        modelOffset(forDisplayOffset: range.lowerBound)..<modelOffset(forDisplayOffset: range.upperBound)
    }
}

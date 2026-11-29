#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Testing

@testable import PercolatorUI

/// The storage rules both composer fields share (#1075): model text <-> display storage with chips, the minimal
/// replacement, canonicalizing and the literal-token check, on plain attributed strings (no text view).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerStorageTests {
    private func storage(_ model: String) -> NSMutableAttributedString {
        NSMutableAttributedString(attributedString: attributed(ComposerTokenText(model: model)))
    }

    private func attributed(_ text: ComposerTokenText) -> NSAttributedString {
        ComposerStorage.attributed(text, attributes: [:]) { token in
            TokenAttachment(token: token, style: .normal, font: .systemFont(ofSize: 13))
        }
    }

    private func chip(at index: Int, in storage: NSAttributedString) -> TokenAttachment? {
        storage.attribute(.attachment, at: index, effectiveRange: nil) as? TokenAttachment
    }

    @Test func modelTextRoundTripsThroughChips() {
        let text = storage("see [Image #1] and [File #007]")
        #expect(text.string == "see \u{FFFC} and \u{FFFC}")
        #expect(chip(at: 4, in: text)?.number == 1)
        #expect(ComposerStorage.modelText(text) == "see [Image #1] and [File #007]")
        #expect(ComposerStorage.modelText(text, range: NSRange(location: 0, length: 5)) == "see [Image #1]")
    }

    /// A marker without a chip (pasted, composed) never reads as a token.
    @Test func strayMarkersAreDropped() {
        let text = NSMutableAttributedString(string: "a\u{FFFC}b")
        #expect(ComposerStorage.modelText(text) == "ab")
        #expect(ComposerStorage.canonicalTarget(text)?.display == "ab")
        #expect(ComposerStorage.mayNeedCanonicalizing(NSRange(location: 1, length: 0), in: text))
    }

    @Test func selectionsConvertAndClamp() {
        let text = storage("a [Image #1] b")
        // The chip is display offset 2; model offsets 2..<12.
        #expect(ComposerStorage.modelSelection(forDisplay: NSRange(location: 3, length: 0), in: text).range == 12..<12)
        #expect(ComposerStorage.modelSelection(forDisplay: NSRange(location: 2, length: 1), in: text).range == 2..<12)
        #expect(ComposerStorage.modelSelection(forDisplay: NSRange(location: 99, length: 5), in: text).range == 14..<14)
        #expect(ComposerStorage.displayRange(forModel: 5..<7, in: text) == NSRange(location: 2, length: 1), "inside a token covers its chip")
        #expect(ComposerStorage.displayRange(forModel: -3..<99, in: text) == NSRange(location: 0, length: 5))
    }

    /// Only the differing middle is replaced: chips before and after it keep their instances.
    @Test func replacementKeepsChipsOutsideTheChange() throws {
        let text = storage("[Image #1] one [File #2]")
        let first = try #require(chip(at: 0, in: text))
        let target = ComposerTokenText(model: "[Image #1] two [File #2]")
        let edit = try #require(ComposerStorage.replacement(in: text, with: target, attributed: attributed(target)))
        #expect(edit.range == NSRange(location: 2, length: 3))
        #expect(edit.replacement.string == "two")
        text.replaceCharacters(in: edit.range, with: edit.replacement)
        #expect(chip(at: 0, in: text) === first)
        #expect(ComposerStorage.modelText(text) == "[Image #1] two [File #2]")
        #expect(ComposerStorage.replacement(in: text, with: target, attributed: attributed(target)) == nil)
    }

    /// A chip whose token changed (another number) is replaced even though both are U+FFFC.
    @Test func replacementSeesAChangedToken() throws {
        let text = storage("x [Image #1]")
        let target = ComposerTokenText(model: "x [Image #2]")
        let edit = try #require(ComposerStorage.replacement(in: text, with: target, attributed: attributed(target)))
        #expect(edit.range == NSRange(location: 2, length: 1))
        #expect((edit.replacement.attribute(.attachment, at: 0, effectiveRange: nil) as? TokenAttachment)?.number == 2)
    }

    /// Never a split surrogate pair (two emoji sharing a lead surrogate).
    @Test func replacementNeverSplitsASurrogatePair() throws {
        let text = storage("😀")
        let target = ComposerTokenText(model: "😁")
        let edit = try #require(ComposerStorage.replacement(in: text, with: target, attributed: attributed(target)))
        #expect(edit.range == NSRange(location: 0, length: 2))
    }

    @Test func literalTokenTextIsNotCanonical() {
        let text = NSMutableAttributedString(string: "look [Image #3]")
        #expect(ComposerStorage.canonicalTarget(text)?.tokens.map(\.number) == [3])
        #expect(ComposerStorage.canonicalTarget(storage("look [Image #3]")) == nil)
    }

    /// A line without both brackets and stray markers needs no scan (ordinary typing).
    @Test func plainLinesNeedNoCanonicalizing() {
        let text = storage("[Image #1]\nplain words")
        #expect(!ComposerStorage.mayNeedCanonicalizing(NSRange(location: 13, length: 1), in: text))
        #expect(ComposerStorage.mayNeedCanonicalizing(NSRange(location: 13, length: 1), in: NSAttributedString(string: "[a]\nx [y]")))
    }

    /// Nil when no regex ran (no brackets after the edit); true only when the edit adds a token.
    @Test func literalTokenCheck() {
        let text = NSAttributedString(string: "see [Image #1")
        #expect(ComposerStorage.makesALiteralToken(text, replacing: [NSRange(location: 13, length: 0)], with: ["]"]) == true)
        #expect(ComposerStorage.makesALiteralToken(text, replacing: [NSRange(location: 0, length: 0)], with: ["x"]) == nil)
        let bracketed = NSAttributedString(string: "[a] b")
        #expect(ComposerStorage.makesALiteralToken(bracketed, replacing: [NSRange(location: 5, length: 0)], with: ["c"]) == false)
        #expect(ComposerStorage.makesALiteralToken(text, replacing: [NSRange(location: 99, length: 0)], with: ["]"]) == nil)
        #expect(ComposerStorage.makesALiteralToken(text, replacing: [], with: []) == nil)
    }

    @Test func editedRangeSpansWhatReplacedTheEdit() {
        #expect(ComposerStorage.editedRange([NSRange(location: 2, length: 3)], ["ab"]) == NSRange(location: 2, length: 2))
        #expect(ComposerStorage.editedRange([NSRange(location: 2, length: 3)], nil) == NSRange(location: 2, length: 3))
        #expect(ComposerStorage.editedRange([], nil) == nil)
    }

    @Test func markersAreStrippedFromTypedText() {
        #expect(ComposerStorage.strippingMarkers("a\u{FFFC}b") == "ab")
        #expect(ComposerStorage.strippingMarkers("ab") == "ab")
    }
}

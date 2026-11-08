import Foundation
import PercolatorClient
import Testing

@testable import PercolatorUI

/// `ComposerTokenText`: the model string (`[Image #n]`) <-> the composer field's display string (one U+FFFC per chip).
@Suite(.timeLimit(.minutes(1))) struct ComposerTokenTextTests {
    private let marker = "\u{FFFC}"
    private let family = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}"

    @Test func plainTextIsUnchanged() {
        let text = ComposerTokenText(model: "just words")
        #expect(text.display == "just words")
        #expect(text.tokens.isEmpty)
    }

    @Test func tokensBecomeOneMarkerEach() {
        let text = ComposerTokenText(model: "look [Image #1] and [File #2]")
        #expect(text.display == "look \(marker) and \(marker)")
        #expect(text.tokens.map(\.number) == [1, 2])
        #expect(text.tokens.map(\.isImage) == [true, false])
        #expect(text.tokens.map(\.modelText) == ["[Image #1]", "[File #2]"])
    }

    @Test func adjacentTokensAreTwoTokens() {
        let text = ComposerTokenText(model: "[Image #1][File #2]")
        #expect(text.display == marker + marker)
        #expect(text.tokens.count == 2)
    }

    @Test(arguments: [
        "[Image #99999999999999999999]", "[Image #1", "[Image #]", "[image #1]", "[Image #1 ]", "[Image 1]", "Image #1]",
    ])
    func malformedStaysText(_ model: String) {
        let text = ComposerTokenText(model: model)
        #expect(text.display == model)
        #expect(text.tokens.isEmpty)
    }

    @Test(arguments: [
        "[Image #0]", "[Image #00]", "[File #007]", "[Image #99999999999999999999]", "[Image #1", "x[Image #3]y", "[Image #1][Image #1]", "none",
    ])
    func agreesWithComposerAttachments(_ model: String) {
        #expect(ComposerTokenText(model: model).tokens.map(\.number) == ComposerAttachments.numbers(in: model))
    }

    @Test func roundTripIsIdentity() {
        let models = [
            "", "plain", "[Image #1]", "[Image #1][File #2]", "[Image #1] start", "end [File #2]", "\(family) [Image #1] x",
            "e\u{0301}[Image #4]e\u{0301}", "a\nb [Image #1]\nc", "a\r\n[File #3]\r\n", "[Image #99999999999999999999] [Image #2]",
            "[File #007]", "x[Image #00]y",
        ]
        for model in models {
            let text = ComposerTokenText(model: model)
            #expect(ComposerTokenText.model(display: text.display, tokens: text.tokens) == model, "\(model)")
            // The field's own adapter (storage display + chips' tokens) maps offsets over the same model text.
            let adapter = ComposerTokenText(display: text.display, tokens: text.tokens)
            #expect(adapter.modelOffset(forDisplayOffset: text.display.utf16.count) == model.utf16.count, "\(model)")
        }
    }

    /// Leading zeros are kept verbatim (identity), the number is the value (`ComposerAttachments` counts `#007` as 7).
    @Test func aLeadingZeroTokenKeepsItsTextAndReadsItsValue() {
        let text = ComposerTokenText(model: "[File #007]")
        #expect(text.tokens == [ComposerTokenText.Token(number: 7, isImage: false, modelText: "[File #007]")])
        #expect(text.tokens.first?.modelText == "[File #007]")
        #expect(text.tokens.first != ComposerTokenText.Token(number: 7, isImage: false))
        #expect(ComposerTokenText.Token(number: 7, isImage: false).modelText == "[File #7]")
        agreesWithComposerAttachments("[File #007] [Image #00]")
    }

    @Test func offsetsMapBothWaysAcrossEmojiAndNewlines() {
        let model = "\(family)\n[Image #1] hi\r\n[File #22]!"
        let text = ComposerTokenText(model: model)
        let prefix = family.utf16.count + 1
        // display: prefix, marker, " hi\r\n", marker, "!"
        #expect(text.display.utf16.count == prefix + 1 + 5 + 1 + 1)
        #expect(text.displayOffset(forModelOffset: 0) == 0)
        #expect(text.displayOffset(forModelOffset: prefix) == prefix)
        #expect(text.displayOffset(forModelOffset: prefix + 10) == prefix + 1)
        #expect(text.displayOffset(forModelOffset: prefix + 10 + 5) == prefix + 1 + 5)
        #expect(text.displayOffset(forModelOffset: model.utf16.count) == text.display.utf16.count)
        #expect(text.modelOffset(forDisplayOffset: prefix + 1) == prefix + 10)
        #expect(text.modelOffset(forDisplayOffset: prefix + 6) == prefix + 15)
        #expect(text.modelOffset(forDisplayOffset: prefix + 7) == prefix + 25)
        #expect(text.modelOffset(forDisplayOffset: text.display.utf16.count) == model.utf16.count)
    }

    @Test func modelOffsetInsideATokenSnapsToItsStart() {
        let text = ComposerTokenText(model: "ab[Image #1]cd")
        for inside in 3...11 { #expect(text.displayOffset(forModelOffset: inside) == 2) }
        #expect(text.displayOffset(forModelOffset: 2) == 2)
        #expect(text.displayOffset(forModelOffset: 12) == 3)
    }

    @Test func rangesExpandOverWholeChips() {
        let text = ComposerTokenText(model: "ab[Image #1]cd")
        #expect(text.displayRange(forModel: 4..<8) == 2..<3)
        #expect(text.displayRange(forModel: 0..<5) == 0..<3)
        #expect(text.displayRange(forModel: 7..<14) == 2..<5)
        #expect(text.displayRange(forModel: 0..<2) == 0..<2)
        #expect(text.displayRange(forModel: 5..<5) == 2..<2)
        #expect(text.modelRange(forDisplay: 1..<4) == 1..<13)
        #expect(text.modelRange(forDisplay: 2..<3) == 2..<12)
    }

    @Test func fewerTokensThanMarkersDropsSurplusMarkers() {
        let tokens = [ComposerTokenText.Token(number: 1, isImage: true)]
        let out = ComposerTokenText.model(display: "a\(marker)b\(marker)c", tokens: tokens)
        #expect(out == "a[Image #1]bc")
    }

    @Test func moreTokensThanMarkersIgnoresTheExtras() {
        let tokens = [ComposerTokenText.Token(number: 1, isImage: true), ComposerTokenText.Token(number: 2, isImage: false)]
        #expect(ComposerTokenText.model(display: "a\(marker)b", tokens: tokens) == "a[Image #1]b")
    }

    @Test func aLiteralMarkerInTheModelIsStrippedFromDisplay() {
        let model = "a\(marker)b [Image #1]\(marker)"
        let text = ComposerTokenText(model: model)
        #expect(text.display == "ab \(marker)")
        #expect(text.tokens.count == 1)
        // Offsets stay consistent around the stripped markers.
        #expect(text.displayOffset(forModelOffset: 2) == 1)
        #expect(text.displayOffset(forModelOffset: model.utf16.count) == text.display.utf16.count)
        #expect(text.modelOffset(forDisplayOffset: text.display.utf16.count) == model.utf16.count)
        #expect(ComposerTokenText.model(display: text.display, tokens: text.tokens) == "ab [Image #1]")
    }

    @Test(arguments: ["\u{0301}", "\u{FE0F}"])
    func aMarkerFollowedByACombiningScalarStillTakesItsToken(_ mark: String) {
        let tokens = [ComposerTokenText.Token(number: 1, isImage: true), ComposerTokenText.Token(number: 2, isImage: false)]
        let out = ComposerTokenText.model(display: "a\(marker)\(mark)b\(marker)c", tokens: tokens)
        #expect(!out.contains(marker))
        #expect(out == "a[Image #1]\(mark)b[File #2]c")
    }

    @Test(arguments: ["[Image #1]\u{0301}", "[Image #\u{0661}]", "[Image #1\u{0301}]", "x[File #2]\u{FE0F}y"])
    func combiningMarksAndNonASCIIDigitsAgreeWithComposerAttachments(_ model: String) {
        let text = ComposerTokenText(model: model)
        #expect(text.tokens.map(\.number) == ComposerAttachments.numbers(in: model), "\(model.unicodeScalars.map(\.value))")
        #expect(ComposerTokenText.model(display: text.display, tokens: text.tokens) == model)
    }

    @Test func theDisplayInitMatchesTheModelInitForCanonicalText() {
        let models = [
            "", "plain", "[Image #1]", "[Image #1][File #2]", "\(family)\n[Image #1] hi\r\n[File #22]!", "e\u{0301}[Image #4]e\u{0301}",
            "[Image #99999999999999999999] [Image #2]",
        ]
        for model in models {
            let text = ComposerTokenText(model: model)
            #expect(ComposerTokenText(display: text.display, tokens: text.tokens) == text, "\(model)")
        }
    }

    @Test func theDisplayInitMapsALiteralTokenAsText() {
        // Storage after undo of a chip conversion: the literal token is text, the chip after it a token.
        let display = "[Image #1] \(marker)"
        let text = ComposerTokenText(display: display, tokens: [ComposerTokenText.Token(number: 2, isImage: false)])
        #expect(text.modelOffset(forDisplayOffset: 11) == 11)
        #expect(text.modelOffset(forDisplayOffset: 12) == 20)
        #expect(text.displayRange(forModel: 11..<20) == 11..<12)
        #expect(text.displayOffset(forModelOffset: 15) == 11)
    }

    @Test func theDisplayInitGivesASurplusMarkerNoModelText() {
        let text = ComposerTokenText(display: "a\(marker)b\(marker)c", tokens: [ComposerTokenText.Token(number: 1, isImage: true)])
        #expect(text.tokens.count == 1)
        // model "a[Image #1]bc": the second marker is zero-length in the model.
        #expect(text.modelOffset(forDisplayOffset: 4) == 12)
        #expect(text.modelOffset(forDisplayOffset: 5) == 13)
        #expect(text.displayOffset(forModelOffset: 12) == 4)
    }

    @Test func rangesAcrossAStrippedMarkerAndMultipleTokens() {
        // model: "a" M "b[Image #1]c[File #2]d" with M a stripped literal marker; display: "ab" chip "c" chip "d".
        let model = "a\(marker)b[Image #1]c[File #2]d"
        let text = ComposerTokenText(model: model)
        #expect(text.display == "ab\(marker)c\(marker)d")
        // model offsets: a 0, M 1, b 2, token1 3..<13, c 13, token2 14..<23, d 23
        #expect(text.displayRange(forModel: 0..<2) == 0..<1)
        #expect(text.displayRange(forModel: 1..<3) == 1..<2)
        #expect(text.displayRange(forModel: 2..<13) == 1..<3)
        #expect(text.displayRange(forModel: 5..<15) == 2..<5)
        #expect(text.displayRange(forModel: 0..<model.utf16.count) == 0..<text.display.utf16.count)
        #expect(text.modelRange(forDisplay: 0..<2) == 0..<3)
        #expect(text.modelRange(forDisplay: 2..<3) == 3..<13)
        #expect(text.modelRange(forDisplay: 2..<5) == 3..<23)
        #expect(text.modelRange(forDisplay: 0..<text.display.utf16.count) == 0..<model.utf16.count)
    }
}

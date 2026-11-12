import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct DeviceNameTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let label: String
        let raw: String
        let expected: String
        var testDescription: String { label }
    }

    private static let acute = "\u{0301}"
    private static let zalgo = "a" + String(repeating: acute, count: 10_000)
    private static let grinning = "\u{1F600}"

    static let hostile: [Case] = [
        Case(label: "line separator", raw: "Mac\u{2028}book", expected: "Macbook"),
        Case(label: "paragraph separator", raw: "Mac\u{2029}book", expected: "Macbook"),
        Case(label: "zero-width space/joiners", raw: "i\u{200B}P\u{200C}h\u{200D}one", expected: "iPhone"),
        Case(label: "word joiner and BOM", raw: "\u{FEFF}iP\u{2060}ad", expected: "iPad"),
        Case(label: "tag characters", raw: "Phone\u{E0001}\u{E0068}\u{E0069}\u{E007F}", expected: "Phone"),
        Case(label: "soft hyphen", raw: "Lap\u{00AD}top", expected: "Laptop"),
        Case(label: "bidi still stripped", raw: "Ma\u{202E}c\u{2066}", expected: "Mac"),
        Case(label: "controls still stripped", raw: "tab\there\u{0085}", expected: "tabhere"),
        Case(label: "only invisible", raw: "\u{200B}\u{2028}\u{FEFF}", expected: DeviceName.fallback),
        Case(label: "huge combining sequence", raw: zalgo, expected: "a" + String(repeating: acute, count: DeviceName.maxCombiningMarks)),
        Case(label: "marks capped per grapheme",
             raw: String(repeating: "e" + String(repeating: acute, count: 30), count: 3),
             expected: String(repeating: "e" + String(repeating: acute, count: DeviceName.maxCombiningMarks), count: 3)),
        Case(label: "four-byte characters fill the bound exactly",
             raw: String(repeating: grinning, count: 150),
             expected: String(repeating: grinning, count: DeviceName.maxLength)),
    ]

    @Test(arguments: hostile) func hostileNames(_ item: Case) {
        let result = DeviceName.sanitized(item.raw)
        #expect(result == item.expected)
        #expect(result.utf8.count <= DeviceName.maxBytes)
        #expect(result.count <= DeviceName.maxLength)
    }

    @Test func manyMarkedGraphemesStayWithinTheByteBound() {
        let raw = String(repeating: "e" + String(repeating: Self.acute, count: 30), count: 200)
        let result = DeviceName.sanitized(raw)
        #expect(result.utf8.count <= DeviceName.maxBytes)
        // Each kept grapheme is "e" + 4 marks = 9 bytes, so the byte cap (not the 100-grapheme cap) decides.
        #expect(result == String(repeating: "e" + String(repeating: Self.acute, count: DeviceName.maxCombiningMarks), count: DeviceName.maxBytes / 9))
    }

    @Test func theByteCutNeverSplitsACharacter() {
        // 11-byte graphemes: 100 of them are 1100 bytes, so the cut lands at the last whole grapheme under 400.
        let heavy = "\u{4E2D}" + String(repeating: Self.acute, count: 4)   // 3 + 8 = 11 bytes
        let result = DeviceName.sanitized(String(repeating: heavy, count: 100))
        #expect(result == String(repeating: heavy, count: DeviceName.maxBytes / 11))
        #expect(result.utf8.count <= DeviceName.maxBytes)
    }

    static let kept: [Case] = [
        Case(label: "Arabic", raw: "هاتف ١", expected: "هاتف ١"),
        Case(label: "Vietnamese", raw: "Điện thoại của Tuấn", expected: "Điện thoại của Tuấn"),
        Case(label: "Hebrew with points", raw: "\u{05E9}\u{05C1}\u{05B8}\u{05DC}\u{05D5}\u{05B9}\u{05DD}", expected: "\u{05E9}\u{05C1}\u{05B8}\u{05DC}\u{05D5}\u{05B9}\u{05DD}"),
        Case(label: "keycap emoji", raw: "Pad 1\u{FE0F}\u{20E3}", expected: "Pad 1\u{FE0F}\u{20E3}"),
        Case(label: "skin tone", raw: "\u{1F44B}\u{1F3FD} hi", expected: "\u{1F44B}\u{1F3FD} hi"),
        Case(label: "emoji ZWJ sequence", raw: "🧑‍💻 Studio", expected: "🧑‍💻 Studio"),
        Case(label: "family ZWJ sequence", raw: "👨‍👩‍👧", expected: "👨‍👩‍👧"),
    ]

    @Test func aJoinerOutsideAnEmojiSequenceIsStripped() {
        #expect(DeviceName.sanitized("a\u{200D}b") == "ab")
        #expect(DeviceName.sanitized("🧑\u{200D}") == "🧑")
        #expect(DeviceName.sanitized("\u{200D}🧑") == "🧑")
        #expect(DeviceName.sanitized("🧑\u{200D}\u{200D}💻") == "🧑💻")
    }

    @Test(arguments: kept) func ordinaryNamesAreKept(_ item: Case) {
        #expect(DeviceName.sanitized(item.raw) == item.expected)
    }

    @Test func isCleanIsTrueOnlyWhenNothingWouldBeStripped() {
        #expect(DeviceName.isClean("🧑‍💻 Studio"))
        #expect(DeviceName.isClean("Pad 1\u{FE0F}\u{20E3}"))
        #expect(!DeviceName.isClean("Stu\u{2028}dio"))
        #expect(!DeviceName.isClean("S\u{200D}tudio"))
        #expect(!DeviceName.isClean(Self.zalgo))
    }

    @Test func isUnsafeCoversEveryStrippedCategory() {
        for scalar: Unicode.Scalar in ["\u{07}", "\u{85}", "\u{200B}", "\u{2028}", "\u{2029}", "\u{FEFF}", "\u{E0041}", "\u{202E}", "\u{061C}"] {
            #expect(DeviceName.isUnsafe(scalar), "U+\(String(scalar.value, radix: 16))")
        }
        for scalar: Unicode.Scalar in ["a", " ", "\u{0301}", "\u{FE0F}", "\u{05B8}"] {
            #expect(!DeviceName.isUnsafe(scalar), "U+\(String(scalar.value, radix: 16))")
        }
    }
}

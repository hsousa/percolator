import Testing
@testable import PercolatorProtocol

/// #1583: an icon's emoji is exactly one.
@Suite(.timeLimit(.minutes(1))) struct EmojiRuleTests {
    @Test(arguments: [
        "🚀", "🏡", "👍🏽", "❤️", "👩‍💻", "👩🏽‍💻", "👨‍👩‍👧‍👦", "🏳️‍🌈", "❤️‍🔥", "🤷🏽‍♂️", "🤷‍♂", "🇵🇹", "🏴\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}", "1️⃣", "#️⃣", "⚡",
    ])
    func oneEmojiIsValid(_ emoji: String) {
        #expect(EmojiRule.isValid(emoji))
        #expect(EmojiRule.normalized(" \(emoji)\n") == emoji)
    }

    @Test(arguments: [
        "", " ", "a", "1", "#", "é", "🚀🏡", "🚀a", "🚀 ", "🇵", "🇵🇹🇵🇹", "🚀\u{301}", "🚀\u{200D}", "\u{200D}🚀", "🚀\u{FE0F}\u{FE0F}", "🚀\u{20E3}", "🚀\u{7}",
        "1\u{FE0F}", "🚀\u{E0067}\u{E007F}", "🏴\u{E0067}", "🚀🏽",
    ])
    func anythingElseIsNot(_ text: String) {
        #expect(!EmojiRule.isValid(text), "\(text.unicodeScalars.map { String($0.value, radix: 16) })")
    }

    @Test func aTextStyleSymbolIsStyledFirst() {
        #expect(!EmojiRule.isValid("\u{2764}"))
        #expect(EmojiRule.normalized("\u{2764}") == "❤️")
        #expect(EmojiRule.normalized("\u{2764}\u{FE0E}") == nil)
        #expect(EmojiRule.normalized("rocket") == nil)
        #expect(EmojiRule.normalized("🚀🏡") == nil)
    }

    @Test func anEndlessSequenceIsRefused() {
        #expect(!EmojiRule.isValid(Array(repeating: "👩", count: 20).joined(separator: "\u{200D}")))
    }
}

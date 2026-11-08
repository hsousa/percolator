import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ProviderIconTests {
    private func info(_ id: String, name: String, icon: String? = nil) -> ProviderInfo {
        ProviderInfo(id: ProviderID(id), displayName: name, available: true, icon: icon)
    }

    @Test func aNamedAssetIsUsedWithALetterSymbolBehindIt() {
        #expect(ProviderIcon.icon(for: info("codex", name: "Codex", icon: "codex")) == ProviderIcon(assetName: "codex", symbol: "c.square.fill"))
    }

    @Test func noIconFallsBackToTheFirstLetter() {
        #expect(ProviderIcon.icon(for: info("gem", name: "Gemini")) == ProviderIcon(assetName: nil, symbol: "g.square.fill"))
    }

    @Test func nilInfoIsClaudesBuiltInMark() {
        #expect(ProviderIcon.icon(for: nil) == ProviderIcon(assetName: "claude", symbol: "c.square.fill"))
    }

    @Test func aClaudeEntryWithoutAnIconGetsTheBuiltInOne() {
        #expect(ProviderIcon.icon(for: info("claude", name: "Claude")).assetName == "claude")
    }

    @Test func anUnknownProviderUsesItsIdAsTheName() {
        #expect(ProviderIcon.icon(for: .unknown(ProviderID("zed"))) == ProviderIcon(assetName: nil, symbol: "z.square.fill"))
    }

    @Test func aNameWithoutALetterGetsTheQuestionMark() {
        #expect(ProviderIcon.icon(for: info("x1", name: "12 🙂")).symbol == "questionmark.square")
    }

    @Test func aHostileAssetNameIsCleanedAndCut() {
        let long = String(repeating: "a", count: 200)
        #expect(ProviderIcon.icon(for: info("p", name: "P", icon: "  \u{202E}x\u{7}y  ")).assetName == "xy")
        #expect(ProviderIcon.icon(for: info("p", name: "P", icon: long)).assetName?.count == ProviderIcon.maxAssetNameLength)
        #expect(ProviderIcon.icon(for: info("p", name: "P", icon: " \u{7} ")).assetName == nil)
    }
}

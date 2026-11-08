import Foundation
import PercolatorClient
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ProviderMarkTests {
    @Test func theCatalogHasEveryListedAsset() {
        #expect(!ProviderAssets.names.isEmpty)
        #if os(macOS)
        for name in ProviderAssets.names {
            #expect(Bundle.module.image(forResource: name) != nil, "no image \(name) in Providers.xcassets")
        }
        #endif
    }

    @Test func aBundledAssetIsDrawnAndAnythingElseFallsBackToTheLetterSymbol() {
        #expect(ProviderMark.drawing(for: ProviderIcon(assetName: "codex", symbol: "c.square.fill")) == .asset("codex"))
        #expect(ProviderMark.drawing(for: ProviderIcon(assetName: "nope", symbol: "n.square.fill")) == .symbol("n.square.fill"))
        #expect(ProviderMark.drawing(for: ProviderIcon(assetName: nil, symbol: "z.square.fill")) == .symbol("z.square.fill"))
        #expect(ProviderMark.drawing(for: ProviderIcon(assetName: "", symbol: "q.square.fill")) == .symbol("q.square.fill"))
    }

    @Test func containsMatchesTheListAndNothingElse() {
        #expect(ProviderAssets.contains("claude"))
        #expect(ProviderAssets.contains("codex"))
        #expect(!ProviderAssets.contains("nope"))
        #expect(!ProviderAssets.contains(""))
    }
}

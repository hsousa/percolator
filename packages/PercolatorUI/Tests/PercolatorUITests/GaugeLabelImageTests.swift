#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #947: a macOS `Menu` label keeps only text and SF Symbols, so the gauge hands it an image of the ring and capsule.
@MainActor @Suite(.timeLimit(.minutes(1))) struct GaugeLabelImageTests {
    private func model(used: Int) -> StatusBarModel {
        var input = StatusBarLadderHostedTests.input
        let settings = AgentSettings(model: "opus", effort: "high")
        input.agent = StatusBarModelTests.agent(settings: settings, effective: settings, context: ContextUsage(usedTokens: used, windowTokens: 200_000))
        return StatusBarModel(input, now: .now)
    }

    private func pixels(_ image: NSImage) -> Int {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        return cg.width * cg.height
    }

    @Test(arguments: [68_000, 150_000, 195_000])
    func theLabelRendersAnImageAtEveryLevel(used: Int) throws {
        let image = try #require(GaugeMenuLabel.image(model: model(used: used), short: false, scheme: .light, scale: 2))
        #expect(image.size.height == ComposerMetrics.statusBarCapsuleHeight)
        #expect(pixels(image) > 0)
    }

    /// The ring takes room beside the figure: the image is wider than the figure's text alone.
    @Test func theImageIncludesTheRing() throws {
        let m = model(used: 68_000)
        let image = try #require(GaugeMenuLabel.image(model: m, short: false, scheme: .light, scale: 2))
        let text = NSHostingView(rootView: Text(verbatim: m.gaugeFigure).monospacedDigit().font(ComposerMetrics.statusBarFont)).fittingSize.width
        #expect(image.size.width >= text + UsageRing.size)
    }

    /// The critical capsule is in the image: wider than the same figure without it (Compact + padding).
    @Test func theCriticalImageCarriesTheCapsule() throws {
        let normal = try #require(GaugeMenuLabel.image(model: model(used: 68_000), short: false, scheme: .light, scale: 2))
        let critical = try #require(GaugeMenuLabel.image(model: model(used: 195_000), short: false, scheme: .light, scale: 2))
        #expect(critical.size.width > normal.size.width)
    }
}
#endif

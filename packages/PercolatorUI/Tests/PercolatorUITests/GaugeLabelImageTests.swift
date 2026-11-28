#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #947: a macOS `Menu` label keeps only text and SF Symbols, so the gauge hands it an image of the ring and capsule
/// (`LiveStatus`, #1071: at rest the ring alone).
@MainActor @Suite(.timeLimit(.minutes(1))) struct GaugeLabelImageTests {
    private func model(used: Int) -> StatusBarModel {
        var input = ComposerToolbarHostedTests.input
        let settings = AgentSettings(model: "opus", effort: "high")
        input.agent = StatusBarModelTests.agent(settings: settings, effective: settings, context: ContextUsage(usedTokens: used, windowTokens: 200_000))
        return StatusBarModel(input, now: .now)
    }

    private func pixels(_ image: NSImage) -> Int {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        return cg.width * cg.height
    }

    private func image(used: Int, fiveHour: Double? = nil) -> NSImage? {
        var status = LiveStatus(model(used: used), runningTasks: 0, step: .full)
        if let fiveHour { status.mergedLimit = "5-hour \(Int(fiveHour * 100))%" }
        return GaugeMenuLabel.image(status: status, fraction: Double(used) / 200_000, scheme: .light, scale: 2)
    }

    @Test(arguments: [68_000, 150_000, 195_000])
    func theLabelRendersAnImageAtEveryLevel(used: Int) throws {
        let image = try #require(image(used: used))
        #expect(image.size.height == ComposerMetrics.statusBarCapsuleHeight)
        #expect(pixels(image) > 0)
    }

    /// At rest the image is the ring alone (no figure).
    @Test func atRestTheImageIsTheRing() throws {
        let image = try #require(image(used: 68_000))
        #expect(image.size.width == UsageRing.size)
    }

    /// A warning adds the figure beside the ring; a merged warning limit adds its own figure too.
    @Test func aWarningAndAMergedLimitWidenTheImage() throws {
        let normal = try #require(image(used: 68_000))
        let warning = try #require(image(used: 168_000))
        let limit = try #require(image(used: 68_000, fiveHour: 0.7))
        #expect(warning.size.width > normal.size.width)
        #expect(limit.size.width > normal.size.width)
    }

    /// The critical capsule is in the image: wider than the same figure without it (Compact + padding).
    @Test func theCriticalImageCarriesTheCapsule() throws {
        let warning = try #require(image(used: 168_000))
        let critical = try #require(image(used: 195_000))
        #expect(critical.size.width > warning.size.width)
    }
}
#endif

#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The refused-model banner and the chip's warning label draw (#814). Hosting builds no accessibility tree, so the ids
/// and the Pick model… menu's items are the app UI test's; here: what lays out.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ModelProblemBannerHostedTests {
    private func fittingSize(_ view: some View) -> NSSize {
        let window = TestWindow(width: 600, height: 200)
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.show()
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        window.close()
        return size
    }

    private func banner(_ source: AgentModelProblem.Source, model: String? = "claude-old") -> some View {
        ModelProblemBanner(
            problem: AgentModelProblem(model: model, source: source), providerName: "Claude",
            models: [ModelInfo(value: "opus", displayName: "Opus"), ModelInfo(value: "claude-old", displayName: "Old")], onFix: { _ in })
    }

    /// Which sources offer Use default is `ModelProblemBannerModelTests`; the banner fills its width either way.
    @Test func theBannerDrawsWithAndWithoutItsUseDefaultButton() {
        #expect(fittingSize(banner(.host)).height > 0)
        #expect(fittingSize(banner(.projectShared)).height > 0)
    }

    @Test func theCLIDefaultBannerDrawsWithoutAModelName() {
        #expect(fittingSize(banner(.cliDefault, model: nil)).height > 0)
    }

    @Test func theChipsWarningAddsItsTriangle() {
        let plain = fittingSize(SettingsChipLabel(text: "Opus"))
        let warning = fittingSize(SettingsChipLabel(text: "Opus", warning: true))
        #expect(warning.width > plain.width)
        let disabled = fittingSize(SettingsChipLabel(text: "Opus", warning: true).disabled(true))
        #expect(disabled.width == plain.width)
    }
}
#endif

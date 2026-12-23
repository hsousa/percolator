#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The chip's warning label draws (#814); the notice's words are `AgentNoticeTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ModelProblemChipHostedTests {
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

    @Test func theChipsWarningAddsItsTriangle() {
        let plain = fittingSize(SettingsChipLabel(text: "Opus"))
        let warning = fittingSize(SettingsChipLabel(text: "Opus", warning: true))
        #expect(warning.width > plain.width)
        let disabled = fittingSize(SettingsChipLabel(text: "Opus", warning: true).disabled(true))
        #expect(disabled.width == plain.width)
    }
}
#endif

import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AgentNoticeRowTests {
    @Test func eachLevelHasItsOwnGlyph() {
        #expect(AgentNoticeStyle.symbol(for: .info) == "info.circle")
        #expect(AgentNoticeStyle.symbol(for: .warning) == "exclamationmark.triangle.fill")
        #expect(AgentNoticeStyle.symbol(for: .error) == "xmark.octagon.fill")
    }

    @Test func theAccessibilityLabelSaysTheLevelFirst() {
        let text = "Claude can't use thinking from another organization"
        #expect(AgentNoticeStyle.accessibilityLabel(for: AgentNotice(level: .warning, text: text)) == "Warning: \(text)")
        #expect(AgentNoticeStyle.accessibilityLabel(for: AgentNotice(level: .info, text: "fyi")) == "Info: fyi")
        #expect(AgentNoticeStyle.accessibilityLabel(for: AgentNotice(level: .error, text: "boom")) == "Error: boom")
    }
}

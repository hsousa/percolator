import Testing
@testable import PercolatorUI

/// The words for a panel's declared capabilities (#1478), shown with "Approve to run" and in Settings > Panels.
@Suite(.timeLimit(.minutes(1))) struct PanelCapabilityTextTests {
    @Test func eachVerbThatNeedsDeclaringHasItsOwnWordsInTheManifestsOrder() {
        let verbs = ["terminal.run", "open.url", "session.create", "session.open", "agent.prompt", "composer.insert"]
        let lines = PanelCapabilityText.lines(verbs)
        #expect(lines?.map(\.id) == verbs.map { "panel-capability-\($0)" })
        #expect(lines?.map(\.text) == [
            "Run commands in a terminal", "Open web pages", "Start sessions", "Open sessions, making a worktree when needed",
            "Send prompts to the session's agent", "Put text or files in the agent's message field",
        ])
    }

    @Test func anEmptyListSaysNothingAndAnUnknownNameShowsAsWritten() {
        #expect(PanelCapabilityText.lines([]) == [PanelCapabilityText.Line(id: "panel-capability-none", text: "Nothing outside the panel")])
        #expect(PanelCapabilityText.lines(["teleport"])?.map(\.text) == ["teleport"])
    }

    @Test func noListFromAnOlderDaemonShowsNothing() {
        #expect(PanelCapabilityText.lines(nil) == nil)
    }
}

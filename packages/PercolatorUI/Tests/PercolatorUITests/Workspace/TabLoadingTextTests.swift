import Testing
@testable import PercolatorUI

/// What VoiceOver says of a loading tab (#1539).
@Suite(.timeLimit(.minutes(1))) struct TabLoadingTextTests {
    @Test func updatingFollowsWhatTheTabSaysAlready() {
        #expect(TabLoadingText.spoken("Focused", isLoading: true) == "Focused, Updating")
        #expect(TabLoadingText.spoken(nil, isLoading: true) == "Updating")
        #expect(TabLoadingText.spoken("Tabs, Issues", isLoading: false) == "Tabs, Issues")
        #expect(TabLoadingText.spoken(nil, isLoading: false).isEmpty)
    }
}

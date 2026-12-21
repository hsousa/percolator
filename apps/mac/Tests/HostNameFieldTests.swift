import PercolatorUI
import Testing
@testable import Percolator_Dev

/// Settings > Remote's Name field once the host answered (#974): text that changes nothing publishes nothing, so the
/// field shows the name the host kept.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostNameFieldTests {
    private static func sent(_ text: String) -> TextDraft {
        var draft = TextDraft("Studio")
        draft.text = text
        draft.markCommitted()
        return draft
    }

    @Test(arguments: ["", "   ", " Studio "])
    func textTheHostReadAsItsNameShowsThatName(_ text: String) {
        #expect(HostNameField.settled(Self.sent(text), sent: text, kept: "Studio").text == "Studio")
    }

    @Test func aTakenNameIsLeftToTheHostsReport() {
        #expect(HostNameField.settled(Self.sent("Mini"), sent: "Mini", kept: "Studio").text == "Mini")
    }

    @Test func textTypedSinceStays() {
        var draft = Self.sent("")
        draft.text = "Min"
        #expect(HostNameField.settled(draft, sent: "", kept: "Studio").text == "Min")
    }
}

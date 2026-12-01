import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The demo host's refusal (#485) reads as its own sentence; a real daemon's `invalidRequest` keeps its wording.
@Suite(.timeLimit(.minutes(1))) struct DemoRefusalMessageTests {
    @Test func theDemoRefusalShowsItsSentence() {
        #expect(ErrorMessage.text(for: DemoRefusal.error) == ErrorMessage.demoRefusalText)
    }

    @Test func aRealInvalidRequestIsNotTheDemoRefusal() {
        let real = ProtocolError(code: .invalidRequest, message: "No such thing.")
        #expect(!real.isDemoRefusal)
        #expect(ErrorMessage.text(for: real) != ErrorMessage.demoRefusalText)
    }
}

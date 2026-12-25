import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #941: which mark each answer leaves behind.
@Suite(.timeLimit(.minutes(1))) struct DecisionLogTests {
    @Test func allowAndDenyMarkTheirToolCall() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .allow)
        log.recordTool(toolUseID: "t2", decision: .deny(message: nil))
        #expect(log.tools == ["t1": .allowed, "t2": .denied])
    }

    @Test func questionAnswersAndMissingIDsLeaveNoMark() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .answers([]))
        log.recordTool(toolUseID: nil, decision: .allow)
        #expect(log == DecisionLog())
    }

    @Test func aLaterAnswerForTheSameCallReplacesTheMark() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .deny(message: nil))
        log.recordTool(toolUseID: "t1", decision: .allow)
        #expect(log.tools["t1"] == .allowed)
    }
}

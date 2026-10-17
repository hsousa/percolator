import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

/// A scripted `AgentConversationSource`: each `follow` hands out the next queued (snapshot, stream) or error.
final class FakeAgentSource: AgentConversationSource, Sendable {
    enum Step: Sendable {
        case stream(ConversationSnapshot, AsyncStream<AgentStreamEvent>)
        case failure(any Error)
    }
    struct Recorded: Equatable, Sendable {
        var prompts: [String] = []
        var interrupts = 0
        var responses: [String] = []
        /// `follow` and `unsubscribe` calls in order.
        var calls: [String] = []
    }
    private let steps = Mutex<[Step]>([])
    private let state = Mutex(Recorded())
    private let sendError = Mutex<(any Error)?>(nil)
    private let followCount = Mutex(0)
    private let respondError = Mutex<(any Error)?>(nil)
    private let holdResponds = Mutex(false)

    var recorded: Recorded { state.withLock { $0 } }
    var follows: Int { followCount.withLock { $0 } }
    func enqueue(_ step: Step) { steps.withLock { $0.append(step) } }
    func failSends(with error: (any Error)?) { sendError.withLock { $0 = error } }
    func failResponds(with error: (any Error)?) { respondError.withLock { $0 = error } }
    /// While true, `respond` doesn't return (to test a respond in flight).
    func holdResponds(_ hold: Bool) { holdResponds.withLock { $0 = hold } }

    /// A stream the test feeds by hand.
    static func makeStream() -> (AsyncStream<AgentStreamEvent>, AsyncStream<AgentStreamEvent>.Continuation) {
        AsyncStream.makeStream(of: AgentStreamEvent.self)
    }

    func follow(agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        followCount.withLock { $0 += 1 }
        state.withLock { $0.calls.append("follow") }
        let next = steps.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        switch next {
        case .stream(let snapshot, let events)?: return (snapshot, events)
        case .failure(let error)?: throw error
        case nil:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
    }

    func prompt(_ text: String, to agent: AgentID) async throws {
        if let error = sendError.withLock({ $0 }) { throw error }
        state.withLock { $0.prompts.append(text) }
    }

    func interrupt(_ agent: AgentID) async throws {
        if let error = sendError.withLock({ $0 }) { throw error }
        state.withLock { $0.interrupts += 1 }
    }

    func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {
        state.withLock { $0.responses.append(requestID) }
        while holdResponds.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        if let error = sendError.withLock({ $0 }) ?? respondError.withLock({ $0 }) { throw error }
    }

    func unsubscribe(agent: AgentID) async throws {
        state.withLock { $0.calls.append("unsubscribe") }
    }
}

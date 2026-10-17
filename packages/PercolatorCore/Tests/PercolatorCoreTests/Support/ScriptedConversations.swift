import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `ConversationSubscribing` the test drives: each subscribe takes the next queued answer (none left: `notFound`).
/// While held, subscribes wait (counted as entered) until `release()`.
actor ScriptedConversations: ConversationSubscribing {
    enum Answer: Sendable {
        case stream(ConversationSnapshot, AsyncStream<AgentStreamEvent>)
        case failure(ProtocolError)
    }

    private var answers: [Answer] = []
    private var held = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    func enqueue(_ answer: Answer) { answers.append(answer) }
    func hold() { held = true }

    func release() {
        held = false
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }

    /// Returns once `count` subscribes have started.
    func waitForCalls(_ count: Int) async {
        while calls < count { await withCheckedContinuation { callWaiters.append($0) } }
    }

    func subscribe(_ agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        calls += 1
        callWaiters.forEach { $0.resume() }
        callWaiters = []
        if held { await withCheckedContinuation { releaseWaiters.append($0) } }
        guard !answers.isEmpty else { throw ProtocolError(code: .notFound, message: "No such agent \(agent)") }
        switch answers.removeFirst() {
        case let .stream(snapshot, events): return (snapshot, events)
        case let .failure(error): throw error
        }
    }
}

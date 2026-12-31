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
    /// What each subscribe asked for: markers for larger tool results or not.
    private(set) var leftOutResults: [Bool] = []

    func enqueue(_ answer: Answer) { answers.append(answer) }
    func hold() { held = true }

    func release() {
        held = false
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }

    /// Wakes the parked `waitFor…` calls so each re-checks (or sees its cancellation): a cancelled test returns instead
    /// of waiting forever (#496). Never opens a hold.
    private func wakeCallWaiters() {
        callWaiters.forEach { $0.resume() }
        callWaiters = []
    }

    /// Returns once `count` subscribes have started (or the caller is cancelled).
    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { callWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeCallWaiters() }
            }
        }
    }

    func subscribe(
        _ agent: AgentID, leavingOutResults: Bool
    ) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        calls += 1
        leftOutResults.append(leavingOutResults)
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

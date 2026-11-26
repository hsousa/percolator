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
        var promptAttachments: [[PromptAttachment]] = []
        var declined: [String?] = []
        var interrupts = 0
        var responses: [String] = []
        /// `follow` and `unsubscribe` calls in order.
        var calls: [String] = []
        var historyBefores: [Int] = []
        var historyLimits: [Int?] = []
        var stops: [String] = []
        var outputOffsets: [Int?] = []
        /// `sendNow:<id>`, `cancel:<id>`, `take:<id>` in call order.
        var queueCalls: [String] = []
    }
    private let steps = Mutex<[Step]>([])
    private let state = Mutex(Recorded())
    private let sendError = Mutex<(any Error)?>(nil)
    private let followCount = Mutex(0)
    private let respondError = Mutex<(any Error)?>(nil)
    private let holdResponds = Mutex(false)
    private let pages = Mutex<[Result<AgentHistoryPage, any Error>]>([])
    private let holdHistory = Mutex(false)
    private let outputs = Mutex<[Result<TaskOutput, any Error>]>([])
    private let stopError = Mutex<(any Error)?>(nil)
    private let holdStops = Mutex(false)
    private let queueError = Mutex<(any Error)?>(nil)
    private let taken = Mutex(QueueTaken(text: ""))

    var recorded: Recorded { state.withLock { $0 } }
    var follows: Int { followCount.withLock { $0 } }
    func enqueue(_ step: Step) { steps.withLock { $0.append(step) } }
    func failSends(with error: (any Error)?) { sendError.withLock { $0 = error } }
    func failResponds(with error: (any Error)?) { respondError.withLock { $0 = error } }
    /// While true, `respond` doesn't return (to test a respond in flight).
    func holdResponds(_ hold: Bool) { holdResponds.withLock { $0 = hold } }

    func enqueuePage(_ page: AgentHistoryPage) { pages.withLock { $0.append(.success(page)) } }
    func enqueuePage(failure error: any Error) { pages.withLock { $0.append(.failure(error)) } }
    /// While true, `history` doesn't return (to test a page load in flight); cancelling the caller throws `CancellationError`.
    func holdHistory(_ hold: Bool) { holdHistory.withLock { $0 = hold } }

    func enqueueOutput(_ output: TaskOutput) { outputs.withLock { $0.append(.success(output)) } }
    func failStops(with error: (any Error)?) { stopError.withLock { $0 = error } }
    /// While true, `stopTask` doesn't return (to test a stop in flight).
    func holdStops(_ hold: Bool) { holdStops.withLock { $0 = hold } }

    func failQueueCalls(with error: (any Error)?) { queueError.withLock { $0 = error } }
    func takes(_ text: String, attachments: [PromptAttachment]? = nil) { taken.withLock { $0 = QueueTaken(text: text, attachments: attachments) } }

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

    func prompt(_ text: String, attachments: [PromptAttachment], declining: String?, to agent: AgentID) async throws {
        if let error = sendError.withLock({ $0 }) { throw error }
        state.withLock { $0.prompts.append(text); $0.promptAttachments.append(attachments); $0.declined.append(declining) }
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

    func history(agent: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage {
        state.withLock { $0.historyBefores.append(before); $0.historyLimits.append(limit) }
        while holdHistory.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        guard let next = pages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.unexpectedResponse }
        return try next.get()
    }

    func unsubscribe(agent: AgentID) async throws {
        state.withLock { $0.calls.append("unsubscribe") }
    }

    func stopTask(agent: AgentID, taskID: String) async throws {
        state.withLock { $0.stops.append(taskID) }
        while holdStops.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        if let error = stopError.withLock({ $0 }) { throw error }
    }

    func taskOutput(agent: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput {
        state.withLock { $0.outputOffsets.append(offset) }
        guard let next = outputs.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.unexpectedResponse }
        return try next.get()
    }

    func queueSendNow(agent: AgentID, id: String) async throws {
        state.withLock { $0.queueCalls.append("sendNow:\(id)") }
        if let error = queueError.withLock({ $0 }) { throw error }
    }

    func queueCancel(agent: AgentID, id: String) async throws {
        state.withLock { $0.queueCalls.append("cancel:\(id)") }
        if let error = queueError.withLock({ $0 }) { throw error }
    }

    func queueTake(agent: AgentID, id: String) async throws -> QueueTaken {
        state.withLock { $0.queueCalls.append("take:\(id)") }
        if let error = queueError.withLock({ $0 }) { throw error }
        return taken.withLock { $0 }
    }
}

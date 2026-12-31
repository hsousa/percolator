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
        var deliveries: [PromptDelivery?] = []
        var interrupts = 0
        var responses: [String] = []
        /// The decision of each accepted response, by request.
        var decisions: [String: PermissionDecision] = [:]
        /// `follow` and `unsubscribe` calls in order.
        var calls: [String] = []
        var historyBefores: [Int] = []
        var historyLimits: [Int?] = []
        var resultIDs: [[String]] = []
        var stops: [String] = []
        var outputOffsets: [Int?] = []
        /// `sendNow:<id>`, `deliver:<id>`, `cancel:<id>`, `take:<id>` in call order.
        var queueCalls: [String] = []
    }
    private let steps = Mutex<[Step]>([])
    private let state = Mutex(Recorded())
    private let sendError = Mutex<(any Error)?>(nil)
    private let followCount = Mutex(0)
    private let respondError = Mutex<(any Error)?>(nil)
    private let respondErrors = Mutex<[String: any Error]>([:])
    private let holdResponds = Mutex(false)
    private let pages = Mutex<[Result<AgentHistoryPage, any Error>]>([])
    private let holdHistory = Mutex(false)
    private let results = Mutex<[Result<AgentToolResults, any Error>]>([])
    private let holdResults = Mutex(false)
    private let outputs = Mutex<[Result<TaskOutput, any Error>]>([])
    private let stopError = Mutex<(any Error)?>(nil)
    private let holdStops = Mutex(false)
    private let queueError = Mutex<(any Error)?>(nil)
    private let taken = Mutex(QueueTaken(text: ""))
    /// #989: a link that takes requests and never answers; `closeLink()` fails every held one (`connectionClosed` or the
    /// given error). A held request whose caller is cancelled throws `CancellationError`.
    private let silence = Mutex(Silence())
    private struct Silence {
        var on = false
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
        var nextID = 0
        var held = 0
    }

    var recorded: Recorded { state.withLock { $0 } }
    var follows: Int { followCount.withLock { $0 } }
    func enqueue(_ step: Step) { steps.withLock { $0.append(step) } }
    func failSends(with error: (any Error)?) { sendError.withLock { $0 = error } }
    func failResponds(with error: (any Error)?) { respondError.withLock { $0 = error } }
    /// Only this request's answers fail.
    func failResponds(to requestID: String, with error: (any Error)?) { respondErrors.withLock { $0[requestID] = error } }
    /// While true, `respond` doesn't return (to test a respond in flight).
    func holdResponds(_ hold: Bool) { holdResponds.withLock { $0 = hold } }

    func enqueuePage(_ page: AgentHistoryPage) { pages.withLock { $0.append(.success(page)) } }
    func enqueuePage(failure error: any Error) { pages.withLock { $0.append(.failure(error)) } }
    /// While true, `history` doesn't return (to test a page load in flight); cancelling the caller throws `CancellationError`.
    func holdHistory(_ hold: Bool) { holdHistory.withLock { $0 = hold } }

    func enqueueResults(_ answer: Result<AgentToolResults, any Error>) { results.withLock { $0.append(answer) } }
    /// While true, `toolResults` doesn't return (to test a fetch in flight).
    func holdResults(_ hold: Bool) { holdResults.withLock { $0 = hold } }

    func enqueueOutput(_ output: TaskOutput) { outputs.withLock { $0.append(.success(output)) } }
    func failStops(with error: (any Error)?) { stopError.withLock { $0 = error } }
    /// While true, `stopTask` doesn't return (to test a stop in flight).
    func holdStops(_ hold: Bool) { holdStops.withLock { $0 = hold } }

    /// Requests from now on are taken and never answered, until `closeLink()` (like a silently dead `DaemonClient`).
    func goSilent() { silence.withLock { $0.on = true } }
    /// Requests held by `goSilent()` so far.
    var heldRequests: Int { silence.withLock { $0.held } }
    /// The link is closed (a failed liveness check, the host removed): every held request throws `error`.
    func closeLink(with error: any Error = ClientError.connectionClosed) {
        let waiters = silence.withLock { state in
            defer { state.waiters = [:]; state.on = false }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    /// A silent link holds the request until `closeLink()`, then throws like a closed `DaemonClient`.
    private func answerOrHang() async throws {
        guard silence.withLock({ $0.on }) else { return }
        let id = silence.withLock { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow: (any Error)? = silence.withLock { state in
                    if Task.isCancelled { return CancellationError() }
                    guard state.on else { return ClientError.connectionClosed }
                    state.waiters[id] = continuation
                    state.held += 1
                    return nil
                }
                if let resumeNow { continuation.resume(throwing: resumeNow) }
            }
        } onCancel: {
            silence.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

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

    func prompt(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery?, to agent: AgentID) async throws {
        try await answerOrHang()
        if let error = sendError.withLock({ $0 }) { throw error }
        state.withLock { $0.prompts.append(text); $0.promptAttachments.append(attachments); $0.declined.append(declining); $0.deliveries.append(delivery) }
    }

    func interrupt(_ agent: AgentID) async throws {
        try await answerOrHang()
        if let error = sendError.withLock({ $0 }) { throw error }
        state.withLock { $0.interrupts += 1 }
    }

    func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {
        try await answerOrHang()
        state.withLock { $0.responses.append(requestID) }
        while holdResponds.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        if let error = sendError.withLock({ $0 }) ?? respondError.withLock({ $0 }) ?? respondErrors.withLock({ $0[requestID] }) { throw error }
        state.withLock { $0.decisions[requestID] = decision }
    }

    func history(agent: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage {
        state.withLock { $0.historyBefores.append(before); $0.historyLimits.append(limit) }
        while holdHistory.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        guard let next = pages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.unexpectedResponse }
        return try next.get()
    }

    func toolResults(agent: AgentID, ids: [String]) async throws -> AgentToolResults {
        state.withLock { $0.resultIDs.append(ids) }
        while holdResults.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        guard let next = results.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.unexpectedResponse }
        return try next.get()
    }

    func unsubscribe(agent: AgentID) async throws {
        state.withLock { $0.calls.append("unsubscribe") }
    }

    func stopTask(agent: AgentID, taskID: String) async throws {
        try await answerOrHang()
        state.withLock { $0.stops.append(taskID) }
        while holdStops.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        if let error = stopError.withLock({ $0 }) { throw error }
    }

    func taskOutput(agent: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput {
        state.withLock { $0.outputOffsets.append(offset) }
        guard let next = outputs.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.unexpectedResponse }
        return try next.get()
    }

    func queueSendNow(agent: AgentID, id: String, deliver: Bool) async throws {
        try await answerOrHang()
        state.withLock { $0.queueCalls.append(deliver ? "deliver:\(id)" : "sendNow:\(id)") }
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

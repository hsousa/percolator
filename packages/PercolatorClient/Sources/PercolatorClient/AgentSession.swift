import Foundation
import Observation
import PercolatorProtocol

/// What `AgentSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol AgentConversationSource: Sendable {
    func follow(agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
    func prompt(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery?, to agent: AgentID) async throws
    func interrupt(_ agent: AgentID) async throws
    func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws
    func unsubscribe(agent: AgentID) async throws
    func history(agent: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage
    func toolResults(agent: AgentID, ids: [String]) async throws -> AgentToolResults
    func stopTask(agent: AgentID, taskID: String) async throws
    func taskOutput(agent: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput
    func queueSendNow(agent: AgentID, id: String, deliver: Bool) async throws
    func queueCancel(agent: AgentID, id: String) async throws
    func queueTake(agent: AgentID, id: String) async throws -> QueueTaken
}

extension DaemonClient: AgentConversationSource {
    public func follow(agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        try await subscribe(agent: agent, capacity: DaemonClient.defaultEventCapacity)
    }
}

/// One agent's conversation as a view model: follows the daemon's stream, keeps the folded `Conversation`, resubscribes
/// from a fresh snapshot after a gap or a lost connection, and publishes what arrived at most once per `flushInterval`.
/// A snapshot holds only the newest items (`hasMore` says older ones exist); `loadOlder()` prepends older pages. A
/// resubscribe starts again from the newest window.
///
/// Events wait in `pending` until a flush folds them into the one stored conversation in place (#637): publishing hands
/// out no second copy whose sharing would make the next event copy every item. A hidden session (`setShown(false)`: warm,
/// no view) schedules no flush and notifies nothing but `tasks`; it folds silently past `hiddenFoldLimit` pending events
/// and publishes once when shown.
///
/// A connection holds one subscription per agent, so share one session per agent (`AgentSessionRegistry`): two sessions
/// following the same agent over one connection would replace each other's subscription.
@MainActor @Observable
public final class AgentSession {
    public enum Phase: Equatable, Sendable {
        case loading, live, reconnecting
        /// The daemon doesn't know the agent (removed or archived): no more resubscribing.
        case unavailable
    }

    public let agentID: AgentID
    /// The last published conversation. Observed as one value: a publish notifies it (and `conversationRevision`) once.
    public var conversation: Conversation {
        access(keyPath: \.conversation)
        return state
    }
    /// The slash commands claude listed the last time it said so (`conversation.info.slashCommands`). A snapshot or a clear
    /// that leaves `info` empty never erases it, so claude's commands stay known (router, popover) after `/clear`.
    public private(set) var slashCommands: [String] = []
    public private(set) var phase: Phase = .loading
    /// The last failed intent (prompt, interrupt, respond), cleared by the next success.
    public private(set) var failure: String? {
        didSet { sendNotConnected = false }
    }
    /// `failure` is a send that failed because the host isn't linked (`NotConnected`, #989): the composer offers Retry
    /// (it sends what came back). Never for other intents (Retry would send the composer's text). Any other write of
    /// `failure` clears it.
    public private(set) var sendNotConnected = false
    /// Requests with a `respond` in flight: the UI disables their buttons, and a second respond is dropped.
    public private(set) var respondingTo: Set<String> = []
    /// What the person answered in this session (#941), for the marks on the answered calls' rows. In memory only.
    public private(set) var decisions = DecisionLog()
    /// The person's in-progress answers to the pending `AskUserQuestion` requests, one card for all of them (#1703):
    /// shared by every view of the agent and kept while the card's view is torn down (#594: a session switch, a tab move).
    /// Nil until the person answers something. Follows `conversation.pendingRequests` (`syncQuestions`).
    private var keptQuestions: QuestionDraft?
    /// `submitQuestions` is sending: the card stays as submitted.
    private var isSubmittingQuestions = false
    /// Requests of the submitted card that were answered and still show as pending.
    private var answeredQuestions: Set<String> = []
    /// The submitted card's answers are on their way: it takes no more input.
    public var areQuestionsSubmitted: Bool { isSubmittingQuestions || !answeredQuestions.isEmpty }
    /// Subagents and background commands, from the daemon's stream. Its own observed value, kept current while hidden
    /// (the workspace's Tasks menu counts a hidden agent's running ones).
    public private(set) var tasks: [AgentTask] = []
    /// `conversation.pendingRequests`, observed on its own (#638): set by a publish only when it changed, so a surface's
    /// request cards and shortcuts don't wake on every streamed chunk.
    public private(set) var pendingRequests: [PermissionRequest] = []
    /// `conversation.items` isn't empty, observed on its own (#638), like `pendingRequests`.
    public private(set) var hasItems = false
    /// Prompts sent during a turn, held by the daemon until it ends (empty when none).
    public var queue: PromptQueue { conversation.queue ?? PromptQueue() }
    /// A prompt `send` handed to the daemon that the conversation doesn't show yet (no new prompt, no new queued one):
    /// the transcript draws it faded. Gone once it lands, or when the send is refused. Else a new session's first prompt
    /// (`StartingPrompts`), until the conversation shows a prompt or the agent couldn't start.
    public var sending: UserMessage? {
        ownSending ?? startingPrompts?.prompt(for: agentID)
    }
    /// The prompt `send` handed to the daemon, until the conversation shows it.
    private var ownSending: UserMessage?
    @ObservationIgnored private let startingPrompts: StartingPrompts?
    /// What the conversation already held when `sending` was sent.
    @ObservationIgnored private var heldBeforeSend = (prompt: String?.none, queued: Set<String>())
    /// Task keys whose stop was asked for and not yet reported: the UI disables their Stop button. A mark expires after
    /// `stopTimeout`, so Stop comes back if Claude never reports the stop (it drops a refused `stop_task` silently).
    public private(set) var stoppingTasks: Set<String> = []
    /// The daemon holds items older than the conversation's first one; `loadOlder()` fetches them.
    public private(set) var hasMore = false
    /// A `loadOlder()` is in flight.
    public private(set) var isLoadingOlder = false
    /// Bumped with every publish of `conversation`; `conversationChanges(since:)` says what each one changed (#628).
    public var conversationRevision: Int {
        access(keyPath: \.conversation)
        return journal.revision
    }

    /// The revision a view showing a warm session again published (`setShown(true)`, #637): everything that arrived
    /// while no view showed it, caught up at once. Not live output: a transcript shows it as it would a loaded one.
    @ObservationIgnored public private(set) var catchUpRevision: Int?

    /// `conversation` is the catch-up publish (`catchUpRevision`): nothing has been published live since it.
    public var isCatchingUp: Bool { catchUpRevision != nil && conversationRevision == catchUpRevision }

    /// What changed in `conversation`'s items since revision `since`; nil when that isn't known (too old, or a snapshot,
    /// a clear or an older page came in between): rebuild from the whole conversation.
    public func conversationChanges(since revision: Int) -> ConversationChanges? { journal.changes(since: revision) }

    @ObservationIgnored let provider: @MainActor () -> (any AgentConversationSource)?
    /// Checks the connection's link answers (`DaemonStore.checkLink`), run beside each intent (#989).
    @ObservationIgnored let linkCheck: @MainActor () async -> Void
    @ObservationIgnored private let flushInterval: Duration
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let stopTimeout: Duration
    @ObservationIgnored private var stopExpiries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// The conversation as of the last fold; changed only by a fold, a snapshot or a prepend, never held elsewhere for long.
    @ObservationIgnored private var state = Conversation()
    /// Left-out results being fetched (`loadToolResults`).
    @ObservationIgnored var resultLoads = ToolResultLoads()
    /// `loadOlder` calls waiting for the page under way: whether it was prepended, nil when its caller was cancelled.
    @ObservationIgnored private var olderWaiters: [CheckedContinuation<Bool?, Never>] = []
    /// Events received since the last fold, in order.
    @ObservationIgnored private var pending: [AgentEvent] = []
    /// Something arrived (or was replaced) since the last publish.
    @ObservationIgnored private var needsPublish = false
    /// A folded event or snapshot may have changed `state.pendingRequests` since the last sync (#638).
    @ObservationIgnored private var requestsMayChange = false
    /// False while warm with no view (`RefCountedSessions`): no flushes, no notifications but `tasks`.
    @ObservationIgnored private(set) var isShown = true
    @ObservationIgnored private var journal = ConversationJournal()
    /// The agent's session topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold

    /// `source` is asked for the connection on every (re)subscribe: `DaemonStore.client` changes when the app reconnects.
    public init(
        agent: AgentID,
        source: @escaping @MainActor () -> (any AgentConversationSource)?,
        flushInterval: Duration = .milliseconds(33),
        backoff: Backoff = .standard,
        stopTimeout: Duration = .seconds(10),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil,
        checkLink: @escaping @MainActor () async -> Void = {},
        startingPrompts: StartingPrompts? = nil
    ) {
        hold = TopicHold(topic)
        self.startingPrompts = startingPrompts
        linkCheck = checkLink
        self.stopTimeout = stopTimeout
        agentID = agent
        provider = source
        self.flushInterval = flushInterval
        self.backoff = backoff
        self.sleep = sleep
    }

    /// Starts following the agent. `previous` (a stopping session's teardown) finishes before the first subscribe, so its
    /// unsubscribe can't cancel this session's subscription.
    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Stops following and unsubscribes, so the daemon stops sending this agent's events to the connection.
    public func stop() async {
        let running = task
        running?.cancel()
        flushTask?.cancel()
        for expiry in stopExpiries.values { expiry.cancel() }
        stopExpiries = [:]
        await running?.value
        task = nil
        flushTask = nil
        guard running != nil else { return }
        if let source = provider() { try? await source.unsubscribe(agent: agentID) }
        await hold.leave()
    }

    // MARK: Intents

    /// The daemon's refusal of the last request made through this model (any intent: `perform` sets it), nil after `send`
    /// starts and after a success; the composer reads `attachmentNotFound` from it right after a refused `send`.
    public private(set) var lastSendError: ProtocolError?

    /// Sends a prompt. False (with `failure` set) if the daemon refused it or there is no connection.
    @discardableResult
    public func send(_ text: String, attachments: [PromptAttachment] = []) async -> Bool {
        await send(text, attachments: attachments, declining: nil, delivery: nil)
    }

    /// The request a message typed now would decline (the oldest pending one).
    public var pendingRequestID: String? { pendingRequests.first?.id }

    /// A message the person typed in the composer: `declining`, the `pendingRequestID` read when they pressed Send, is
    /// declined if still pending and the message goes next (#930, `AgentPromptParams.declining`). The app's own prompts
    /// use `send`. `delivery` (#1512): into the running turn when the agent takes it there, or after it.
    @discardableResult
    public func sendTyped(_ text: String, attachments: [PromptAttachment] = [], declining: String?, delivery: PromptDelivery = .now) async -> Bool {
        // Read before the send: the requests are gone once it is answered.
        let declined = pendingRequests.contains { $0.id == declining } ? pendingRequests : []
        let sent = await send(text, attachments: attachments, declining: declining, delivery: delivery)
        if sent { for request in declined { decisions.recordTool(toolUseID: request.toolUseID, decision: .deny(message: nil)) } }
        return sent
    }

    private func send(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery?) async -> Bool {
        lastSendError = nil
        let id = "sending-" + UUID().uuidString.lowercased()
        heldBeforeSend = (lastPromptID, Set(state.queue?.items.map(\.id) ?? []))
        ownSending = UserMessage(
            id: id, text: text, parentToolUseID: nil, attachments: attachments.isEmpty ? nil : attachments)
        // `info` is the client's, for the row above: the daemon fills its own.
        let wire = attachments.map { PromptAttachment(number: $0.number, id: $0.id) }
        let accepted = await perform(.message) { try await $0.prompt(text, attachments: wire, declining: declining, delivery: delivery, to: self.agentID) }
        if !accepted, ownSending?.id == id { ownSending = nil }
        return accepted
    }

    /// The newest top-level prompt's id.
    private var lastPromptID: String? {
        for item in state.items.reversed() {
            if case .user(let message) = item, message.parentToolUseID == nil { return message.id }
        }
        return nil
    }

    /// Drops `sending` once the conversation shows it, in the publish that does (a first prompt: any prompt, queued or not).
    private func noteSendLanded() {
        let prompt = lastPromptID
        if let startingPrompts, startingPrompts.prompt(for: agentID) != nil, prompt != nil || !(state.queue?.items.isEmpty ?? true) {
            startingPrompts.remove(agentID)
        }
        guard ownSending != nil else { return }
        let queued = state.queue?.items.contains { !heldBeforeSend.queued.contains($0.id) } ?? false
        if queued || (prompt != nil && prompt != heldBeforeSend.prompt) { ownSending = nil }
    }

    public func interrupt() async {
        _ = await perform(.interrupt) { try await $0.interrupt(self.agentID) }
    }

    /// Starts a queued prompt now (the daemon interrupts the turn), or with `deliver` sends it into the running turn (#1512). False (with `failure` set) if refused; `notFound` (it
    /// already left the queue) is false but not a failure.
    @discardableResult
    public func sendNow(_ id: String, deliver: Bool = false) async -> Bool {
        await perform(.queue, ignoring: .notFound) { try await $0.queueSendNow(agent: self.agentID, id: id, deliver: deliver) }
    }

    /// Drops a queued prompt. `notFound` (it already left the queue) is not a failure.
    public func cancelQueued(_ id: String) async {
        _ = await perform(.queue, ignoring: .notFound) { try await $0.queueCancel(agent: self.agentID, id: id) }
    }

    /// Removes a queued prompt and returns its text and attachments for the composer. Nil if it already left the queue
    /// (silent) or the call failed (`failure` set).
    public func takeQueued(_ id: String) async -> QueueTaken? {
        var taken: QueueTaken?
        _ = await perform(.queue, ignoring: .notFound) { taken = try await $0.queueTake(agent: self.agentID, id: id) }
        return taken
    }

    /// Answers a pending request. A second call while one is in flight is dropped, and `notFound` (the request was
    /// already answered, here or from another window) is not a failure.
    @discardableResult
    public func respond(to requestID: String, decision: PermissionDecision) async -> Bool {
        guard respondingTo.insert(requestID).inserted else { return false }
        defer { respondingTo.remove(requestID) }
        let toolUseID = conversation.pendingRequests.first { $0.id == requestID }?.toolUseID
        let sent = await perform(.answer, ignoring: .notFound) { try await $0.respond(to: requestID, decision: decision, agent: self.agentID) }
        if sent { decisions.recordTool(toolUseID: toolUseID, decision: decision) }
        return sent
    }

    /// The question card (#1703): every pending question and the person's answers so far.
    public var questionDraft: QuestionDraft { keptQuestions ?? QuestionDraft(requests: pendingRequests) }

    /// Keeps the person's answers. Dropped unless `draft` asks what the card asks now: a view's late write after a
    /// request came or went must not bring the old questions back. Dropped once submitted: what shows is what was sent.
    public func setQuestionDraft(_ draft: QuestionDraft) {
        guard !areQuestionsSubmitted, !draft.requestIDs.isEmpty, draft.asksSame(as: questionDraft) else { return }
        keptQuestions = draft
    }

    /// Sends each request its own answers, in order. The card holds still until every answered request is gone, then keeps
    /// what couldn't be sent (`failure` says why); a request another window answered is no failure. Stops at the first
    /// failure. A second call meanwhile is dropped.
    public func submitQuestions() async {
        guard !areQuestionsSubmitted, let decisions = keptQuestions?.decisions() else { return }
        isSubmittingQuestions = true
        for (requestID, decision) in decisions {
            if await respond(to: requestID, decision: decision) {
                answeredQuestions.insert(requestID)
            } else if failure != nil {
                break
            }
        }
        isSubmittingQuestions = false
        syncQuestions()
    }

    /// Brings the kept answers in line with the published requests, unless a submitted card still waits for its answered
    /// requests to go.
    private func syncQuestions() {
        guard !isSubmittingQuestions else { return }
        if !answeredQuestions.isEmpty {
            // The same id asking something else is a new request (the answered one went unseen, between two publishes).
            let waits = pendingRequests.contains { answeredQuestions.contains($0.id) && keptQuestions?.asks($0) == true }
            guard !waits else { return }
            answeredQuestions = []
        }
        guard let kept = keptQuestions else { return }
        let next = kept.reconciled(with: pendingRequests)
        if next != kept { keptQuestions = next.id == kept.id && !next.requestIDs.isEmpty ? next : nil }
    }

    /// Asks the daemon to stop the running task with this key. One request per task until Claude reports it (a second call is
    /// dropped); `notFound` (it went away meanwhile) is not a failure.
    @discardableResult
    public func stopTask(_ key: String) async -> Bool {
        guard let task = tasks.first(where: { $0.key == key }), task.isRunning, stoppingTasks.insert(key).inserted else { return false }
        let accepted = await perform(.task, ignoring: .notFound) { try await $0.stopTask(agent: self.agentID, taskID: task.id) }
        if accepted { expireStopMark(key) } else { stoppingTasks.remove(key) }
        return accepted
    }

    private func expireStopMark(_ key: String) {
        stopExpiries[key]?.cancel()
        stopExpiries[key] = Task { [sleep, stopTimeout] in
            guard (try? await sleep(stopTimeout)) != nil, !Task.isCancelled else { return }
            stoppingTasks.remove(key)
            stopExpiries[key] = nil
        }
    }

    /// A command's output (`TaskOutput`); throws without a connection.
    public func taskOutput(_ taskID: String, offset: Int?) async throws -> TaskOutput {
        guard let source = provider() else { throw ClientError.connectionClosed }
        return try await source.taskOutput(agent: agentID, taskID: taskID, offset: offset)
    }

    /// Fetches the page just before the oldest item held and prepends it. While a page is loading, waits for that one and
    /// answers as it did (#1704: a transcript filling its view and another reader ask at once); asks itself when that
    /// one's caller went away. Does nothing when the daemon has nothing older, or without a connection. A page that no longer joins the conversation (a resubscribe
    /// replaced the window meanwhile) is dropped; the person can ask again. True only if a page was prepended.
    @discardableResult
    public func loadOlder(limit: Int? = nil) async -> Bool {
        while isLoadingOlder {
            if let loaded = await withCheckedContinuation({ olderWaiters.append($0) }) { return loaded }
            if Task.isCancelled { return false }
        }
        guard hasMore, let source = provider() else { return false }
        isLoadingOlder = true
        var outcome: Bool? = false
        defer {
            isLoadingOlder = false
            let waiters = olderWaiters
            olderWaiters = []
            for waiter in waiters { waiter.resume(returning: outcome) }
        }
        let before = state.baseIndex
        do {
            let page = try await source.history(agent: agentID, before: before, limit: limit)
            guard state.baseIndex == before, page.firstIndex + page.items.count == before else { return false }
            // Pending events note item indexes against the window they land in: fold them before it grows.
            fold()
            state.prepend(page.items, toolResults: page.toolResults, cutTurn: page.cutTurn)
            journal.noteReset()
            needsPublish = true
            hasMore = page.hasMore
            failure = nil
            publish()
            outcome = true
            return true
        } catch is CancellationError {
            // The view that asked went away (a `.task` or `onAppear` cancelled); nothing failed.
            outcome = nil
            return false
        } catch let error where Self.lostConnection(error) && !(error is ProtocolError) {
            // The reconnect's snapshot replaces the window anyway.
            return false
        } catch {
            failure = (error as? ProtocolError)?.message ?? String(describing: error)
            return false
        }
    }

    /// Runs one intent on the current connection. No connection fails at once; a link that takes the request and never
    /// answers is checked beside it (`linkCheck`, #989), so a silently dead one is closed and the request fails within
    /// the check's deadline instead of the transport watchdog's. The check is never cancelled with its request:
    /// `checkLink` runs one at a time, so it may be guarding another intent's request too. Nothing is ever retried here.
    private func perform(
        _ intent: NotConnected.Intent, ignoring ignored: ProtocolError.Code? = nil,
        _ operation: (any AgentConversationSource) async throws -> Void
    ) async -> Bool {
        guard let source = provider() else {
            fail(intent, lost: false)
            return false
        }
        Task { await linkCheck() }
        do {
            try await operation(source)
            failure = nil
            return true
        } catch let error as ProtocolError where error.code == ignored {
            failure = nil
            return false
        } catch let error as ProtocolError {
            lastSendError = error
            // #561: this window isn't verified as the person; the daemon's sentence doesn't say how to fix it.
            failure = error.code == .personRequired ? PersonVerification.refusal : error.message
            return false
        } catch let error where Self.lostConnection(error) {
            fail(intent, lost: true)
            return false
        } catch {
            lastSendError = nil
            failure = String(describing: error)
            return false
        }
    }

    /// The link went away under the request: `connectionClosed`, or whatever ended the transport (`DaemonClient` fails
    /// pending requests with it, e.g. `WebSocketTransportError.silent` from a failed liveness check). Not the client's
    /// other errors nor a cancellation.
    private static func lostConnection(_ error: any Error) -> Bool {
        if let error = error as? ClientError { return error == .connectionClosed }
        return !(error is CancellationError)
    }

    private func fail(_ intent: NotConnected.Intent, lost: Bool) {
        lastSendError = nil
        failure = NotConnected.text(intent, lost: lost)
        sendNotConnected = intent == .message
    }

    // MARK: Stream

    /// Consecutive resubscribes allowed without a wait, after streams the daemon ended on purpose and that delivered nothing else.
    private static let maxImmediateResubscribes = 3

    private func run() async {
        var attempt = 0
        var immediateStreak = 0
        while !Task.isCancelled {
            var endedByDaemon = false
            // Remote daemons admit the stream only once the agent's session topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let (snapshot, events) = try await source.follow(agent: agentID)
                    attempt = 0
                    // The snapshot holds whatever was still pending from the previous stream.
                    pending = []
                    let known = state.toolResults
                    state = snapshot.conversation
                    keepLoadedResults(known)
                    journal.noteReset()
                    requestsMayChange = true
                    needsPublish = true
                    hasMore = snapshot.hasMore
                    flushNow()
                    phase = .live
                    for await event in events {
                        receive(event.event)
                        if case .conversationCleared = event.event {
                            hasMore = false
                            endedByDaemon = true
                        } else {
                            immediateStreak = 0
                            endedByDaemon = false
                        }
                    }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where error.code == .notFound {
                    failure = error.message
                    phase = .unavailable
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            if Task.isCancelled { return }
            flushNow()
            // The daemon ends the stream after `conversationCleared` so that the follower rebuilds from what it holds now: that
            // is not a failure, so no wait. (`DaemonClient` swallows `streamDropped`, so a dropped stream backs off as usual.)
            if endedByDaemon, immediateStreak < Self.maxImmediateResubscribes {
                immediateStreak += 1
                attempt = 0
                continue
            }
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    private static func clearsActivity(_ event: AgentEvent) -> Bool {
        switch event {
        case .turnCompleted, .processExited: true
        default: false
        }
    }

    /// The events `Conversation.apply` changes `pendingRequests` for.
    private static func changesRequests(_ event: AgentEvent) -> Bool {
        switch event {
        case .permissionRequested, .permissionResolved, .turnCompleted, .processExited, .conversationCleared: true
        default: false
        }
    }

    // MARK: Publishing (#637)

    /// Pending events a hidden session holds before folding them silently (a hidden agent may stream for hours).
    static let hiddenFoldLimit = 512

    /// Events waiting for the next fold (for tests).
    var pendingEventCount: Int { pending.count }

    /// Where the conversation's items live (for tests: a fold that copied them moved them).
    var itemsBufferAddress: UnsafeRawPointer? { state.items.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) } }

    /// A view shows the session (true), or none does while it stays warm (false). Showing publishes what arrived meanwhile.
    public func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            let before = journal.revision
            publish()
            if journal.revision != before { catchUpRevision = journal.revision }
        } else {
            flushTask?.cancel()
            flushTask = nil
        }
    }

    private func receive(_ event: AgentEvent) {
        pending.append(event)
        needsPublish = true
        if isShown {
            scheduleFlush()
        } else if case .taskUpdated = event {
            fold()
            syncTasks()
        } else if pending.count >= Self.hiddenFoldLimit {
            fold()
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [sleep, flushInterval] in
            try? await sleep(flushInterval)
            guard !Task.isCancelled else { return }
            self.publish()
        }
    }

    /// Publishes now if shown; a hidden session only folds and keeps `tasks` current.
    private func flushNow() {
        guard isShown else {
            fold()
            syncTasks()
            return
        }
        publish()
    }

    /// Applies the pending events to `state` in place, noting each in the journal; the revision ends at `publish`.
    private func fold() {
        guard !pending.isEmpty else { return }
        for event in pending {
            let itemCount = state.items.count
            // Only the events that end a turn clear every tool's activity; nothing to copy otherwise.
            let activity = Self.clearsActivity(event) ? Array(state.toolActivity.keys) : []
            state.apply(event)
            journal.note(event, itemCount: itemCount, activity: activity, in: state)
            if Self.changesRequests(event) { requestsMayChange = true }
        }
        pending.removeAll(keepingCapacity: true)
    }

    /// The results held, as of the last fold.
    var heldResults: [String: ToolResult] { state.toolResults }

    /// Puts `results` in the conversation and publishes; their rows are the only ones to rebuild.
    func replaceResults(_ results: [ToolResult]) {
        guard !results.isEmpty else { return }
        for result in results { state.toolResults[result.toolUseID] = result }
        journal.noteResults(results.map(\.toolUseID))
        needsPublish = true
        flushNow()
    }

    /// A new snapshot is in `state`: results already fetched stay (`known`: what was held before it), and what was being
    /// fetched is asked for again by the rows that show it.
    private func keepLoadedResults(_ known: [String: ToolResult]) {
        resultLoads.restart()
        for (id, result) in state.toolResults where result.leftOut == true {
            if let held = known[id], held.leftOut != true { state.toolResults[id] = held }
        }
    }

    private func syncTasks() {
        if state.tasks != tasks { tasks = state.tasks }
    }

    private func publish() {
        flushTask?.cancel()
        flushTask = nil
        guard needsPublish else { return }
        let signpost = Perf.client.beginInterval(Perf.Name.agentPublish, id: Perf.client.makeSignpostID())
        defer { Perf.client.endInterval(Perf.Name.agentPublish, signpost) }
        needsPublish = false
        withMutation(keyPath: \.conversation) {
            fold()
            journal.commit()
        }
        syncTasks()
        noteSendLanded()
        // Compared only after an event that can change them: a request's input may be large, chunks come every flush.
        if requestsMayChange {
            requestsMayChange = false
            if state.pendingRequests != pendingRequests { pendingRequests = state.pendingRequests }
        }
        if state.items.isEmpty == hasItems { hasItems = !state.items.isEmpty }
        if let commands = state.info?.slashCommands, !commands.isEmpty, commands != slashCommands { slashCommands = commands }
        if !stoppingTasks.isEmpty { stoppingTasks = stoppingTasks.filter { key in state.tasks.contains { $0.key == key && $0.isRunning } } }
        syncQuestions()
    }
}

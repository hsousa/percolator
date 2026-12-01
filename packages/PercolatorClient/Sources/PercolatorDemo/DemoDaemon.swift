import Foundation
import PercolatorClient
import PercolatorProtocol

/// A stand-in for `percolatord`, in this process: it speaks the real wire (framed JSON envelopes and terminal data frames)
/// to a real `DaemonClient`, so the app's stores and models run unchanged against it. It holds a small made-up state and
/// keeps it like the daemon does: events for every change, agent streams for subscribers, a seen flag cleared by looking.
/// Anything that would change a real Mac answers `DemoRefusal`. Nothing leaves the process.
actor DemoDaemon {
    /// How long a canned reply, or the work an allowed approval was waiting for, takes.
    static let replyDelay = Duration.seconds(1)

    private let fixtures: DemoFixtures
    private let clock: any Clock<Duration>
    private var projects: [Project]
    private var sessions: [Session]
    private var conversations: [AgentID: Conversation] = [:]
    private var agentSeq: [AgentID: UInt64] = [:]
    private var subscribed: Set<AgentID> = []
    private var eventSeq: UInt64 = 0
    private var visible: Set<SessionID> = []
    private var terminalStream: [TerminalID: UInt32] = [:]
    private var terminalOffset: [TerminalID: UInt64] = [:]
    private var transport: DemoTransport?
    private var inbox: Task<Void, Never>?
    /// The canned reply each agent is waiting on (one at a time: a second prompt joins it).
    private var replying: [AgentID: Task<Void, Never>] = [:]

    private init(fixtures: DemoFixtures, clock: any Clock<Duration>) {
        self.fixtures = fixtures
        self.clock = clock
        projects = fixtures.projects()
        sessions = fixtures.sessions()
        for session in sessions {
            for agent in session.agents { conversations[agent.id] = fixtures.conversation(for: agent.id) }
        }
    }

    /// A daemon with its client end: frames sent into the transport are answered on it.
    static func start(clock: any Clock<Duration> = ContinuousClock(), now: Date = Date()) -> (daemon: DemoDaemon, transport: DemoTransport) {
        let (inbound, continuation) = AsyncStream.makeStream(of: Frame.self)
        let daemon = DemoDaemon(fixtures: DemoFixtures(host: DemoFixtures.hostID, now: now), clock: clock)
        let transport = DemoTransport(
            toDaemon: { continuation.yield($0) },
            onCancel: {
                continuation.finish()
                Task { await daemon.stop() }
            }
        )
        Task { await daemon.run(inbound, transport: transport) }
        return (daemon, transport)
    }

    func stop() {
        inbox?.cancel()
        for task in replying.values { task.cancel() }
        transport?.finish()
    }

    private func run(_ inbound: AsyncStream<Frame>, transport: DemoTransport) {
        self.transport = transport
        // One task, one frame at a time: requests are answered in the order they were sent, as on a daemon's connection.
        inbox = Task { [weak self] in
            for await frame in inbound {
                guard let self else { return }
                await self.receive(frame)
            }
        }
    }

    // MARK: Receiving

    private func receive(_ frame: Frame) {
        switch frame.kind {
        case .control:
            guard case .request(let id, let request)? = try? Envelope(frame: frame) else { return }
            answer(id: id, request)
        case .data:
            if let input = TerminalData(frame: frame) { terminalInput(input) }
        case .upload:
            break
        }
    }

    private func send(_ envelope: Envelope) {
        guard let frame = try? envelope.frame() else { return }
        transport?.deliver(frame)
    }

    private func answer(id: UInt64, _ request: Request) {
        let response: Response
        do { response = try handle(request) } catch { response = .failure(error) }
        send(.response(id: id, response))
        followUp(request)
    }

    // MARK: Requests

    private func handle(_ request: Request) throws(ProtocolError) -> Response {
        switch request {
        case .hello: return .welcome(welcome())
        case .agentSubscribe(let target): return try subscribe(target.agentID)
        case .agentUnsubscribe(let target):
            subscribed.remove(target.agentID)
            return .accepted
        case .agentPrompt(let params): return try prompt(params)
        case .agentRespond(let params): return try respond(params)
        case .agentInterrupt: return .accepted
        case .sessionMarkSeen(let target): return .session(try markSeen(target.sessionID))
        case .sessionVisible(let params): return visibleSessions(params.sessionIDs)
        case .terminalSubscribe(let params): return try subscribe(params)
        case .terminalUnsubscribe(let target):
            terminalStream[target.terminalID] = nil
            return .accepted
        case .terminalResize: return .accepted
        case .notificationsSubscribe, .sidebarApply: return .accepted
        case .deviceList: return .devices([])
        case .remoteStatus: return .remoteStatus(RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0))
        default: throw DemoRefusal.error
        }
    }

    /// Work that runs after the answer went out (events follow their cause).
    private func followUp(_ request: Request) {
        switch request {
        case .terminalSubscribe(let params): replay(params.terminalID)
        default: break
        }
    }

    private func welcome() -> Welcome {
        Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "demo", hostID: DemoFixtures.hostID,
            snapshot: Snapshot(projects: projects, sessions: sessions, accounts: [], usage: [:]),
            seq: eventSeq, epoch: "demo"
        )
    }

    // MARK: State

    private func publish(_ event: Event) {
        eventSeq += 1
        send(.event(SequencedEvent(seq: eventSeq, event: event)))
    }

    private func index(of id: SessionID) throws(ProtocolError) -> Int {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "No such session.") }
        return index
    }

    private func sessionIndex(ofAgent agent: AgentID) throws(ProtocolError) -> Int {
        guard let index = sessions.firstIndex(where: { $0.agents.contains { $0.id == agent } }) else {
            throw ProtocolError(code: .notFound, message: "No such agent.")
        }
        return index
    }

    /// Changes the agent and its session together, then tells every client.
    private func update(agent id: AgentID, _ change: (inout Agent, inout Session) -> Void) {
        guard let index = try? sessionIndex(ofAgent: id), let slot = sessions[index].agents.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions[index]
        var agent = session.agents[slot]
        change(&agent, &session)
        session.agents[slot] = agent
        sessions[index] = session
        publish(.sessionUpserted(session))
    }

    private func conversationEvent(_ agent: AgentID, _ event: AgentEvent) {
        conversations[agent, default: Conversation()].apply(event)
        let seq = (agentSeq[agent] ?? 0) + 1
        agentSeq[agent] = seq
        if subscribed.contains(agent) { send(.stream(AgentStreamEvent(agentID: agent, seq: seq, event: event))) }
    }

    private func subscribe(_ agent: AgentID) throws(ProtocolError) -> Response {
        _ = try sessionIndex(ofAgent: agent)
        subscribed.insert(agent)
        return .conversation(ConversationSnapshot(agentID: agent, conversation: conversations[agent] ?? Conversation(), seq: agentSeq[agent] ?? 0))
    }

    // MARK: Agents

    private func prompt(_ params: AgentPromptParams) throws(ProtocolError) -> Response {
        let session = sessions[try sessionIndex(ofAgent: params.agentID)]
        let agent = params.agentID
        conversationEvent(agent, .userMessage(UserMessage(id: UUID().uuidString, text: params.text, parentToolUseID: nil, sentAt: Date())))
        guard replying[agent] == nil else { return .accepted }
        if session.agents.first(where: { $0.id == agent })?.pendingRequest != nil {
            // The card stays: the agent answers the message, the approval is still its to wait on.
            reply(agent, saying: DemoFixtures.cannedReply, endingTurn: false)
        } else {
            update(agent: agent) { agent, session in
                agent.turn = .running
                session.status = .running
            }
            reply(agent, saying: DemoFixtures.cannedReply, endingTurn: true)
        }
        return .accepted
    }

    private func respond(_ params: AgentRespondParams) throws(ProtocolError) -> Response {
        let agent = params.agentID
        let session = sessions[try sessionIndex(ofAgent: agent)]
        guard session.agents.first(where: { $0.id == agent })?.pendingRequest?.requestID == params.requestID else {
            throw ProtocolError(code: .notFound, message: "That request is no longer pending.")
        }
        let allowed: Bool
        switch params.decision {
        case .allow, .answers: allowed = true
        case .deny: allowed = false
        }
        conversationEvent(agent, .permissionResolved(PermissionResolution(requestID: params.requestID, outcome: allowed ? .allowed : .denied)))
        update(agent: agent) { agent, session in
            agent.pendingRequest = nil
            agent.turn = .running
            session.status = .running
        }
        if allowed {
            conversationEvent(agent, .toolResult(ToolResult(toolUseID: "tool-theme", content: "Build complete! (4.2s)", isError: false, truncated: false)))
            reply(agent, saying: "The build passes: the dark theme compiles and follows the system appearance.", endingTurn: true)
        } else {
            reply(agent, saying: "Understood, I won't build. The theme changes are in place whenever you want to check them.", endingTurn: true)
        }
        return .accepted
    }

    /// After a moment the agent says `text`; with `endingTurn` its turn ends too: the session goes idle, unread unless
    /// someone is looking.
    private func reply(_ agent: AgentID, saying text: String, endingTurn: Bool) {
        let clock = clock
        replying[agent] = Task { [weak self] in
            try? await clock.sleep(for: Self.replyDelay)
            guard !Task.isCancelled else { return }
            await self?.complete(agent, saying: text, endingTurn: endingTurn)
        }
    }

    private func complete(_ agent: AgentID, saying text: String, endingTurn: Bool) {
        replying[agent] = nil
        conversationEvent(agent, .assistantBlocks(AssistantBlocks(messageID: UUID().uuidString, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)], sentAt: Date())))
        guard endingTurn else { return }
        conversationEvent(agent, .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1000, costUSD: nil, endedAt: Date())))
        let watching = (try? sessionIndex(ofAgent: agent)).map { visible.contains(sessions[$0].id) } ?? false
        update(agent: agent) { agent, session in
            agent.turn = nil
            session.status = .idle
            session.unread = !watching
            session.lastActivityAt = Date()
        }
    }

    // MARK: Seen

    private func markSeen(_ id: SessionID) throws(ProtocolError) -> Session {
        let index = try index(of: id)
        guard sessions[index].unread else { return sessions[index] }
        sessions[index].unread = false
        publish(.sessionUpserted(sessions[index]))
        return sessions[index]
    }

    /// Looking at a finished session acknowledges it, as the daemon does.
    private func visibleSessions(_ ids: [SessionID]) -> Response {
        visible = Set(ids)
        for id in ids { _ = try? markSeen(id) }
        return .accepted
    }

    // MARK: Terminals

    private func terminal(_ id: TerminalID) throws(ProtocolError) -> TerminalInfo {
        guard let info = sessions.lazy.flatMap(\.terminals).first(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such terminal.")
        }
        return info
    }

    private var scrollback: Data { Data(DemoFixtures.scrollback.joined().utf8) }

    private func subscribe(_ params: TerminalSubscribeParams) throws(ProtocolError) -> Response {
        let info = try terminal(params.terminalID)
        terminalStream[params.terminalID] = params.streamID
        let end = UInt64(scrollback.count)
        terminalOffset[params.terminalID] = end
        return .terminalStream(TerminalSubscription(
            terminalID: params.terminalID, streamID: params.streamID, replayStart: 0, replayEnd: end, cols: 80, rows: 24, info: info
        ))
    }

    private func replay(_ id: TerminalID) {
        guard let stream = terminalStream[id] else { return }
        transport?.deliver(TerminalData(streamID: stream, offset: 0, bytes: scrollback).frame())
    }

    /// Typed input never reaches a shell: it gets one canned line back.
    private func terminalInput(_ input: TerminalData) {
        guard let (id, _) = terminalStream.first(where: { $0.value == input.streamID }) else { return }
        let line = Data(DemoFixtures.echoLine.utf8)
        let offset = terminalOffset[id] ?? 0
        terminalOffset[id] = offset + UInt64(line.count)
        transport?.deliver(TerminalData(streamID: input.streamID, offset: offset, bytes: line).frame())
    }
}

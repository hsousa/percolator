import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins the wire surface of each protocol version. Policy: any change to these lists (or the data-frame layout)
/// bumps `ProtocolVersion.current`; edit the CURRENT version's entry only together with the bump, never retroactively.
@Suite struct WireSurfaceTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "n", path: "/", isGitRepository: false)
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "n", workspace: .root, status: .idle,
        agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let agent = AgentID(host: host, local: "a")
    static let terminal = TerminalID(host: host, local: "t")
    static let info = TerminalInfo(id: terminal, name: "n", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    /// Exhaustive on purpose: adding a case breaks this build, forcing a deliberate edit here.
    static func method(_ request: Request) -> String {
        switch request {
        case .hello: "hello"
        case .projectAdd: "project.add"
        case .sessionCreate: "session.create"
        case .sessionArchive: "session.archive"
        case .agentPrompt: "agent.prompt"
        case .agentInterrupt: "agent.interrupt"
        case .agentRespond: "agent.respond"
        case .agentSubscribe: "agent.subscribe"
        case .agentUnsubscribe: "agent.unsubscribe"
        case .terminalOpen: "terminal.open"
        case .terminalClose: "terminal.close"
        case .terminalResize: "terminal.resize"
        case .terminalSubscribe: "terminal.subscribe"
        case .terminalUnsubscribe: "terminal.unsubscribe"
        }
    }

    static func kind(_ response: Response) -> String {
        switch response {
        case .welcome: "welcome"
        case .project: "project"
        case .session: "session"
        case .accepted: "accepted"
        case .conversation: "conversation"
        case .terminal: "terminal"
        case .terminalStream: "terminalStream"
        case .failure: "failure"
        }
    }

    static func name(_ event: Event) -> String {
        switch event {
        case .projectUpserted: "project.upserted"
        case .sessionUpserted: "session.upserted"
        }
    }

    static func type(_ envelope: Envelope) -> String {
        switch envelope {
        case .request: "req"
        case .response: "res"
        case .event: "evt"
        case .stream: "stream"
        case .terminalNotice: "tnote"
        }
    }

    static func allRequests() -> [Request] {
        let target = AgentTarget(agentID: agent)
        let terminalTarget = TerminalTarget(terminalID: terminal)
        return [
            .hello(Hello(protocolVersion: 0, clientKind: .test)),
            .projectAdd(ProjectAddParams(path: "/")),
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: nil)),
            .sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)),
            .agentPrompt(AgentPromptParams(agentID: agent, text: "")),
            .agentInterrupt(target),
            .agentRespond(AgentRespondParams(agentID: agent, requestID: "r", decision: .allow)),
            .agentSubscribe(target),
            .agentUnsubscribe(target),
            .terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24)),
            .terminalClose(terminalTarget),
            .terminalResize(TerminalResizeParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 1)),
            .terminalUnsubscribe(terminalTarget),
        ]
    }

    static func allResponses() -> [Response] {
        [
            .welcome(Welcome(protocolVersion: 0, daemonVersion: "", hostID: host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)),
            .project(project),
            .session(session),
            .accepted,
            .conversation(ConversationSnapshot(agentID: agent, conversation: Conversation(), seq: 0)),
            .terminal(info),
            .terminalStream(TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: info)),
            .failure(ProtocolError(code: .internalError, message: "")),
        ]
    }

    static func allEvents() -> [Event] { [.projectUpserted(project), .sessionUpserted(session)] }

    static func allEnvelopes() -> [Envelope] {
        [
            .request(id: 1, .projectAdd(ProjectAddParams(path: "/"))),
            .response(id: 1, .accepted),
            .event(SequencedEvent(seq: 1, event: .projectUpserted(project))),
            .stream(AgentStreamEvent(agentID: agent, seq: 1, event: .toolResult(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false)))),
            .terminalNotice(TerminalNotice(terminalID: terminal, streamID: 1, kind: .exited)),
        ]
    }

    static let requestSurfaces: [Int: [String]] = [
        1: ["hello", "project.add", "session.create", "session.archive"],
        2: ["hello", "project.add", "session.create", "session.archive", "agent.prompt", "agent.interrupt", "agent.respond",
            "agent.subscribe", "agent.unsubscribe", "terminal.open", "terminal.close", "terminal.resize",
            "terminal.subscribe", "terminal.unsubscribe"],
    ]
    static let responseSurfaces: [Int: [String]] = [
        1: ["welcome", "project", "session", "accepted", "failure"],
        2: ["welcome", "project", "session", "accepted", "conversation", "terminal", "terminalStream", "failure"],
    ]
    static let eventSurfaces: [Int: [String]] = [
        1: ["project.upserted", "session.upserted"],
        2: ["project.upserted", "session.upserted"],
    ]
    static let envelopeSurfaces: [Int: [String]] = [
        1: ["req", "res", "evt"],
        2: ["req", "res", "evt", "stream", "tnote"],
    ]
    /// Data-frame header: u32 BE stream ID + u64 BE offset (introduced with version 2).
    static let dataHeaderLengths: [Int: Int] = [2: 12]

    @Test func currentVersionMatchesItsPinnedRequests() {
        #expect(Self.requestSurfaces[ProtocolVersion.current] == Self.allRequests().map(Self.method))
    }

    @Test func requestMethodsMatchTheirExhaustivePin() {
        for request in Self.allRequests() { #expect(request.method == Self.method(request)) }
    }

    @Test func currentVersionMatchesItsPinnedResponseKinds() {
        #expect(Self.responseSurfaces[ProtocolVersion.current] == Self.allResponses().map(Self.kind))
    }

    @Test func currentVersionMatchesItsPinnedEvents() {
        #expect(Self.eventSurfaces[ProtocolVersion.current] == Self.allEvents().map(Self.name))
        for event in Self.allEvents() { #expect(event.name == Self.name(event)) }
    }

    @Test func currentVersionMatchesItsPinnedEnvelopeTypes() throws {
        #expect(Self.envelopeSurfaces[ProtocolVersion.current] == Self.allEnvelopes().map(Self.type))
        for envelope in Self.allEnvelopes() {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(envelope)) as? [String: Any]
            #expect(json?["type"] as? String == Self.type(envelope))
        }
    }

    @Test func currentVersionMatchesItsPinnedDataHeader() {
        #expect(Self.dataHeaderLengths[ProtocolVersion.current] == TerminalData.headerLength)
    }

    @Test func everyPinnedVersionIsAtMostCurrent() {
        for version in Self.requestSurfaces.keys { #expect(version <= ProtocolVersion.current) }
    }
}

import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// The person-only gate in `DaemonServer` (ADR 0005, #490), over the real socket: who proceeds, who is refused, and
/// the approval round trip between an unverified client and the person.
@Suite(.timeLimit(.minutes(1))) struct PersonGateTests {
    typealias FakeVerifier = PersonConnectionTests.FakeVerifier

    /// Answers every request `.accepted` and records what reached it.
    actor Recorder: RequestHandling {
        private(set) var handled: [String] = []
        /// The `unverified` flag (#520) each non-hello request reached the handler with.
        private(set) var unverified: [Bool] = []

        func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?, unverified: Bool) async -> Response {
            if case .hello = request {} else { self.unverified.append(unverified) }
            return await handle(request, connection: connection, isRemote: isRemote, scope: scope)
        }

        func handle(_ request: Request) async -> Response {
            if case .hello = request {
                return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0))
            }
            handled.append(request.method)
            return .accepted
        }
    }

    final class Paired: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ value: Bool) { self.value = value }
        var current: Bool { lock.withLock { value } }
    }

    static let tickets = (0..<4).map { String(repeating: String(format: "%02x", $0 + 0xa0), count: PersonTicket.hexLength / 2) }
    static let setting = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true)))
    static let respond = Request.agentRespond(AgentRespondParams(
        agentID: AgentID(host: HostID(rawValue: "t"), local: "a"), requestID: "r", decision: .allow
    ))

    struct Rig {
        let temp: TempDir
        let socket: URL
        let server: DaemonServer
        let persons: PersonConnections
        let approvals: PersonApprovals
        let recorder: Recorder
        let hub: EventHub

        init(
            enforcing: Bool = true, paired: Bool = false, toolTokens: ToolTokenRegistry? = nil,
            typists: TerminalTypists? = nil, originTerminal: TerminalID? = nil
        ) async throws {
            temp = try TempDir()
            socket = temp.url.appending(path: "d.sock")
            persons = PersonConnections(verifier: FakeVerifier(Set(PersonGateTests.tickets)))
            let hub = EventHub()
            self.hub = hub
            approvals = PersonApprovals(publish: { _ = hub.publish($0) })
            let paired = Paired(paired)
            if enforcing {
                let asker: (@Sendable (UUID) async -> PersonAsker)? = typists.map { typists in
                    { @Sendable _ in PersonAsker(origin: PersonOrigin.unknownLocal, provenance: originTerminal.flatMap(typists.provenance(for:))) }
                }
                await persons.enforce(approvals: approvals, paired: { paired.current }, asker: asker)
            }
            recorder = Recorder()
            server = DaemonServer(socketPath: socket, handler: recorder, hub: hub, toolTokens: toolTokens, persons: persons)
            try await server.start()
        }

        func stop() async {
            await server.stop()
            temp.remove()
        }

        func person(_ index: Int = 0) async throws -> DaemonClient {
            try await DaemonClient.connect(socketPath: socket, clientKind: .mac, personTicket: PersonGateTests.tickets[index]).client
        }

        func stranger() async throws -> DaemonClient {
            try await DaemonClient.connect(socketPath: socket, clientKind: .cli).client
        }
    }

    static func failure(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { return error.code }
        return nil
    }

    /// The next `person.approval` `client` receives.
    static func nextApproval(_ client: DaemonClient) async -> PersonApprovalRequest? {
        for await event in client.events {
            if case .personApprovalRequested(let request) = event.event { return request }
        }
        return nil
    }

    static func nextResolved(_ client: DaemonClient) async -> String? {
        for await event in client.events {
            if case .personApprovalResolved(let id) = event.event { return id }
        }
        return nil
    }

    @Test func thePersonProceedsWithoutBeingAsked() async throws {
        let rig = try await Rig()
        let person = try await rig.person()
        #expect(try await person.request(Self.setting) == .accepted)
        #expect(try await person.request(Self.respond) == .accepted)
        #expect(await rig.recorder.handled == ["host.setSetting", "agent.respond"])
        #expect(await rig.approvals.count == 0)
        await person.close()
        await rig.stop()
    }

    @Test func openRequestsKeepTodaysAuthority() async throws {
        let rig = try await Rig()
        let stranger = try await rig.stranger()
        #expect(try await stranger.request(.accountList) == .accepted)
        #expect(await rig.recorder.handled == ["account.list"])
        await stranger.close()
        await rig.stop()
    }

    @Test func withoutEnforcementNothingIsGated() async throws {
        let rig = try await Rig(enforcing: false)
        let stranger = try await rig.stranger()
        #expect(try await stranger.request(Self.setting) == .accepted)
        #expect(try await stranger.request(Self.respond) == .accepted)
        await stranger.close()
        await rig.stop()
    }

    @Test func nobodyToAskIsRefusedWithoutAnApproval() async throws {
        let rig = try await Rig()
        let stranger = try await rig.stranger()
        #expect(Self.failure(try await stranger.request(Self.setting)) == .personRequired)
        #expect(await rig.approvals.count == 0)
        #expect(await rig.recorder.handled.isEmpty)
        await stranger.close()
        await rig.stop()
    }

    @Test func anAnswerFromANonPersonIsRefusedNeverAsked() async throws {
        let rig = try await Rig()
        let person = try await rig.person()
        let stranger = try await rig.stranger()
        #expect(Self.failure(try await stranger.request(Self.respond)) == .personRequired)
        let answer = Request.personApprovalAnswer(PersonApprovalAnswerParams(id: "x", allow: true))
        #expect(Self.failure(try await stranger.request(answer)) == .personRequired)
        #expect(await rig.approvals.count == 0)
        #expect(await rig.recorder.handled.isEmpty)
        await stranger.close()
        await person.close()
        await rig.stop()
    }

    @Test func aToolIsRefused() async throws {
        let tokens = ToolTokenRegistry()
        let token = await tokens.mint(scope: ToolScope(
            sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), agentID: AgentID(host: HostID(rawValue: "t"), local: "a")
        ))
        let rig = try await Rig(toolTokens: tokens)
        let person = try await rig.person()
        let (tool, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token)
        #expect(Self.failure(try await tool.request(Self.setting)) == .personRequired)
        #expect(Self.failure(try await tool.request(Self.respond)) == .personRequired)
        #expect(await rig.approvals.count == 0)
        await tool.close()
        await person.close()
        await rig.stop()
    }

    /// #520: the handler hears which local non-tool callers the enforcing gate doesn't know as the person.
    @Test func theHandlerIsToldWhichCallersAreUnverified() async throws {
        let tokens = ToolTokenRegistry()
        let token = await tokens.mint(scope: ToolScope(
            sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), agentID: AgentID(host: HostID(rawValue: "t"), local: "a")
        ))
        let rig = try await Rig(toolTokens: tokens)
        let stranger = try await rig.stranger()
        let person = try await rig.person()
        let (tool, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token)
        _ = try await stranger.request(.accountList)
        _ = try await person.request(.accountList)
        _ = try await tool.request(.accountList)
        #expect(await rig.recorder.unverified == [true, false, false])
        await tool.close()
        await person.close()
        await stranger.close()
        await rig.stop()
    }

    @Test func withoutEnforcementNoCallerIsUnverified() async throws {
        let rig = try await Rig(enforcing: false)
        let stranger = try await rig.stranger()
        _ = try await stranger.request(.accountList)
        #expect(await rig.recorder.unverified == [false])
        await stranger.close()
        await rig.stop()
    }

    @Test func thePersonAllowsOnce() async throws {
        let rig = try await Rig()
        let person = try await rig.person()
        let stranger = try await rig.stranger()
        async let asked = stranger.request(Self.setting)
        let request = try #require(await Self.nextApproval(person))
        #expect(request.summary == "Change the host setting xcslot.shims")
        #expect(request.origin == PersonOrigin.unknownLocal)
        #expect(await rig.recorder.handled.isEmpty)
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: true))) == .accepted)
        #expect(try await asked == .accepted)
        #expect(await rig.recorder.handled == ["host.setSetting"])
        #expect(await Self.nextResolved(person) == request.id)
        // Once: the next request asks again.
        async let again = stranger.request(Self.setting)
        let second = try #require(await Self.nextApproval(person))
        #expect(second.id != request.id)
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: second.id, allow: false))) == .accepted)
        #expect(Self.failure(try await again) == .personDenied)
        #expect(await rig.recorder.handled == ["host.setSetting"])
        await stranger.close()
        await person.close()
        await rig.stop()
    }

    @Test func aSecondAnswerFindsNothing() async throws {
        let rig = try await Rig()
        let person = try await rig.person(0)
        let other = try await rig.person(1)
        let stranger = try await rig.stranger()
        async let asked = stranger.request(Self.setting)
        let request = try #require(await Self.nextApproval(person))
        let deny = Request.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: false))
        let allow = Request.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: true))
        #expect(try await person.request(deny) == .accepted)
        #expect(Self.failure(try await other.request(allow)) == .notFound)
        #expect(Self.failure(try await asked) == .personDenied)
        #expect(await rig.recorder.handled.isEmpty)
        await stranger.close()
        await other.close()
        await person.close()
        await rig.stop()
    }

    @Test func theAskerDisconnectingResolvesIt() async throws {
        let rig = try await Rig()
        let person = try await rig.person()
        let stranger = try await rig.stranger()
        let asking = Task { try await stranger.request(Self.setting) }
        let request = try #require(await Self.nextApproval(person))
        await stranger.close()
        #expect(await Self.nextResolved(person) == request.id)
        #expect(await rig.approvals.count == 0)
        asking.cancel()
        _ = try? await untilCancelled(asking)
        #expect(await rig.recorder.handled.isEmpty)
        await person.close()
        await rig.stop()
    }

    /// A paired device is the person by pairing: served past the remote gate (`run`, hello replayed as `serveRemote` does).
    @Test func aPairedDeviceProceedsAndAnswers() async throws {
        let (client, server) = LoopbackTransport.pair()
        let persons = PersonConnections(verifier: FakeVerifier([]))
        let approvals = PersonApprovals(publish: { _ in })
        await persons.enforce(approvals: approvals, paired: { true })
        let recorder = Recorder()
        let served = DaemonServer.Served(
            handler: recorder, hub: EventHub(), conversations: nil, terminals: nil, diffs: nil, files: nil, ports: nil,
            notifications: nil, slots: nil, sessions: nil, attachments: nil, simulatorLanes: nil, simulatorStates: nil,
            browserMedia: nil, videoStreams: nil, connectionID: UUID(), streamStopTimeout: .seconds(1), clock: ContinuousClock(),
            kind: .remote(source: "peer"), remote: nil, toolTokens: nil, persons: persons, deviceID: { "device" }
        )
        let hello = try Envelope.request(id: 1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))).frame()
        let serving = Task { await DaemonServer.run(served, on: server, frames: server.frames.makeAsyncIterator(), replaying: hello) }
        var replies = client.frames.makeAsyncIterator()
        func response(_ id: UInt64) async throws -> Response? {
            while let frame = try await replies.next() {
                if case .response(id, let response) = try Envelope(frame: frame) { return response }
            }
            return nil
        }
        _ = try await response(1)
        try await client.send(Envelope.request(id: 2, Self.setting).frame())
        #expect(try await response(2) == .accepted)
        // An unverified asker's approval, answered from the phone.
        let stranger = UUID()
        async let asked = approvals.ask(summary: "s", origin: "o", asker: stranger)
        #expect(await waitFor { await approvals.count == 1 })
        let id = try #require(await approvals.pendingRequests().first?.id)
        try await client.send(Envelope.request(id: 3, .personApprovalAnswer(PersonApprovalAnswerParams(id: id, allow: true))).frame())
        #expect(try await response(3) == .accepted)
        #expect(await asked == .allowed)
        #expect(await recorder.handled == ["host.setSetting"])
        client.cancel()
        _ = await untilCancelled { await serving.value }
    }

    @Test func aPairedDeviceIsSomeoneToAsk() async throws {
        let rig = try await Rig(paired: true)
        let stranger = try await rig.stranger()
        async let asked = stranger.request(Self.setting)
        #expect(await waitFor { await rig.approvals.count == 1 })
        let id = try #require(await rig.approvals.pendingRequests().first?.id)
        #expect(await rig.approvals.answer(id: id, allow: true))
        #expect(try await asked == .accepted)
        await stranger.close()
        await rig.stop()
    }

    @Test func aPersonConnectingLaterGetsTheOpenApprovals() async throws {
        let rig = try await Rig(paired: true)
        let stranger = try await rig.stranger()
        async let asked = stranger.request(Self.setting)
        #expect(await waitFor { await rig.approvals.count == 1 })
        let person = try await rig.person()
        let request = try #require(await Self.nextApproval(person))
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: true))) == .accepted)
        #expect(try await asked == .accepted)
        await stranger.close()
        await person.close()
        await rig.stop()
    }

    // MARK: Typing provenance (#491)

    static let term = TerminalID(host: HostID(rawValue: "t"), local: "term")

    /// Asks once as a stranger and returns the approval's provenance (the person then denies it).
    static func askedProvenance(_ rig: Rig) async throws -> String? {
        let person = try await rig.person()
        let stranger = try await rig.stranger()
        async let asked = stranger.request(Self.setting)
        let request = try #require(await Self.nextApproval(person))
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: false))) == .accepted)
        #expect(Self.failure(try await asked) == .personDenied)
        await stranger.close()
        await person.close()
        await rig.stop()
        return request.provenance
    }

    @Test func anApprovalNotesWhoTypedIntoItsOriginTerminal() async throws {
        let typists = TerminalTypists(clock: ManualClock())
        typists.typed(Self.term, by: .other("an agent"))
        let rig = try await Rig(typists: typists, originTerminal: Self.term)
        #expect(try await Self.askedProvenance(rig) == ", after typing from an agent")
    }

    @Test func noOriginTerminalMeansNoNote() async throws {
        let typists = TerminalTypists(clock: ManualClock())
        typists.typed(Self.term, by: .other("an agent"))
        let rig = try await Rig(typists: typists, originTerminal: nil)
        #expect(try await Self.askedProvenance(rig) == nil)
    }

    @Test func anOriginTerminalNobodyElseTypedIntoHasNoNote() async throws {
        let typists = TerminalTypists(clock: ManualClock())
        typists.typed(TerminalID(host: HostID(rawValue: "t"), local: "elsewhere"), by: .other("an agent"))
        let rig = try await Rig(typists: typists, originTerminal: Self.term)
        #expect(try await Self.askedProvenance(rig) == nil)
    }
}

/// The daemon's own wiring (#490): approvals published through `StateStore` reach the person; the answer lets the
/// request through to the real handler.
@Suite(.timeLimit(.minutes(1))) struct DaemonPersonGateTests {
    @Test func aRealDaemonAsksThePersonAndRunsTheRequestOnAllow() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        await daemon.enforcePersonGate()
        let ticket = daemon.personTickets.issue()
        let (person, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .mac, personTicket: ticket)
        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .cli)
        async let asked = stranger.request(.pairingApprove(id: "nobody"))
        let request = try #require(await PersonGateTests.nextApproval(person))
        #expect(request.summary == "Pair a new device with this Mac")
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: true))) == .accepted)
        // Through to the handler, which finds no such pairing.
        let answer = try await asked
        #expect(PersonGateTests.failure(answer) != nil)
        #expect(PersonGateTests.failure(answer) != .personDenied)
        await stranger.close()
        await person.close()
        await daemon.stop()
    }

    /// The UI-test switch (#492) turns on the same gate: a host setting from a stranger reaches the person, who denies it.
    @Test func theDebugSwitchAsksThePersonForAHostSetting() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        #expect(await daemon.enforcePersonGateIfRequested(environment: ["PERCOLATOR_PERSON_GATE": "1"]))
        let ticket = daemon.personTickets.issue()
        let (person, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .mac, personTicket: ticket)
        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        async let asked = stranger.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true))))
        let request = try #require(await PersonGateTests.nextApproval(person))
        #expect(request.summary == "Change the host setting xcslot.shims")
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: false))) == .accepted)
        #expect(PersonGateTests.failure(try await asked) == .personDenied)
        await stranger.close()
        await person.close()
        await daemon.stop()
    }

    /// The real resolver (#500): the asker's peer pid, read at accept, is placed among the session roots (here the
    /// test process stands in for a terminal's shell), so the approval names that terminal and notes who typed there.
    @Test func aRealDaemonNamesTheAskersTerminalAndWhoTypedThere() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        let terminal = PersonOriginTests.terminal
        let session = PersonOriginTests.stored(name: "snout", tab: "zsh")
        let project = Project(id: session.projectID, name: "snout", path: temp.url.path, isGitRepository: false)
        try await daemon.manager.store.addProject(at: project.path) { project }
        try await daemon.manager.store.insert(session)
        let roots: [SessionID: [SessionRoot]] = [session.id: [SessionRoot(pid: getpid(), source: .terminal(terminal))]]
        await daemon.enforcePersonGate(roots: { roots })
        daemon.terminals.typists.typed(terminal, by: .unverifiedLocal)
        let (person, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .mac, personTicket: daemon.personTickets.issue())
        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .cli)
        async let asked = stranger.request(.pairingApprove(id: "nobody"))
        let request = try #require(await PersonGateTests.nextApproval(person))
        #expect(request.origin == "from the shell in “snout” ▸ “zsh”")
        #expect(request.provenance == ", after typing from a program outside the Percolator app")
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: false))) == .accepted)
        #expect(PersonGateTests.failure(try await asked) == .personDenied)
        await stranger.close()
        await person.close()
        await daemon.stop()
    }

    /// Outside every session the asker is named by its executable and terminal (the live peer: this test process).
    @Test func aRealDaemonNamesAProgramOutsidePercolator() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        await daemon.enforcePersonGate()
        let (person, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .mac, personTicket: daemon.personTickets.issue())
        let (stranger, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .cli)
        async let asked = stranger.request(.pairingApprove(id: "nobody"))
        let request = try #require(await PersonGateTests.nextApproval(person))
        let program = try #require(PeerProcess.program(of: getpid()))
        #expect(request.origin == PersonOrigin.text(.program(program), session: nil))
        #expect(request.origin != PersonOrigin.unknownLocal)
        #expect(request.provenance == nil)
        #expect(try await person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: request.id, allow: false))) == .accepted)
        #expect(PersonGateTests.failure(try await asked) == .personDenied)
        await stranger.close()
        await person.close()
        await daemon.stop()
    }
}

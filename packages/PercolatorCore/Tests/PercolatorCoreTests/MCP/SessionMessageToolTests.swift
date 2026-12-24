import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_list` and `session_send` (#701, ADR 0012): an agent lists the host's live sessions and messages one. The daemon
/// admits both from a tool connection only for its own session; releasing a held message is the person's.
@Suite(.timeLimit(.minutes(1))) struct SessionMessageToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ name: String, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, name, arguments: arguments)
        await harness.finish()
        return result
    }

    private let target = "test:s-2"

    // MARK: Tool arguments

    @Test func aSendPassesTheTrimmedTextAndTheAnswerSaysWhatHappened() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, "session_send", #"{"session": "test:s-2", "text": "  look at Foo \n"}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("Delivered") == true)
        #expect(await context.workspaceCalls == [.send(to: "test:s-2", text: "look at Foo")])
    }

    @Test(arguments: [
        (SessionSendStatus.queued, "Queued"), (.held, "Held for the person"),
    ])
    func theAnswerWordsQueuedAndHeld(status: SessionSendStatus, word: String) async throws {
        let context = FakeToolContext()
        await context.setSendAnswer(SessionSent(status: status, reason: "too deep"))
        let result = await Self.run(context, "session_send", #"{"session": "test:s-2", "text": "x"}"#)
        #expect(result.text?.contains(word) == true, "\(result.text ?? "")")
    }

    @Test(arguments: [
        #"{}"#, #"{"session": "test:s-2"}"#, #"{"text": "x"}"#, #"{"session": "nocolon", "text": "x"}"#, #"{"session": "test:s-2", "text": ""}"#,
        #"{"session": "test:s-2", "text": "   "}"#, #"{"session": 4, "text": "x"}"#, #"{"session": "test:s-2", "text": "x", "extra": 1}"#,
    ])
    func aBadSendSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, "session_send", arguments).isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aTooLongTextSendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: SessionSendParams.maxTextBytes + 1)
        #expect(await Self.run(context, "session_send", #"{"session": "test:s-2", "text": "\#(long)"}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aDaemonRefusalIsTheToolErrorText() async throws {
        let context = FakeToolContext()
        await context.fail(with: ToolError("A session can only message sessions on its own host"))
        let result = await Self.run(context, "session_send", #"{"session": "test:s-2", "text": "x"}"#)
        #expect(result.isError == true)
        #expect(result.text?.contains("own host") == true)
    }

    @Test func theListShowsIdNameProjectStatusOutcomeAndOwnChildrenGit() async throws {
        let context = FakeToolContext()
        let project = ProjectID(host: HostID(rawValue: "test"), local: "p")
        await context.setListAnswer([
            SessionDigest(id: SessionID(host: HostID(rawValue: "test"), local: "s-1"), name: "epic", projectID: project, projectName: "snout", status: .idle),
            SessionDigest(
                id: SessionID(host: HostID(rawValue: "test"), local: "s-2"), name: "fix-a", projectID: project, projectName: "snout", status: .running,
                outcome: SessionOutcome(state: .blocked, summary: "needs a key", at: .distantPast), isChild: true, git: GitSummary(branch: "fix-a", additions: 3, ahead: 1),
                model: "haiku", effort: "low"
            ),
        ])
        let result = await Self.run(context, "session_list", "{}")
        let text = try #require(result.text)
        #expect(text.contains("test:s-1 \"epic\" in project \"snout\" [idle]"))
        #expect(text.contains("(your child)") && text.contains("reported blocked: needs a key") && text.contains("git: fix-a, +3"))
        #expect(text.contains("model haiku, effort low"))
        #expect(!(text.components(separatedBy: "\n").first { $0.contains("test:s-1") } ?? "").contains("model"))
        #expect(await context.workspaceCalls == [.list])
    }

    @Test func anEmptyListSaysSo() async throws {
        let result = await Self.run(FakeToolContext(), "session_list", "{}")
        #expect(result.text == "No live sessions.")
    }

    @Test func theListTakesNoArguments() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, "session_list", #"{"x": 1}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func theDescriptionsSayInformationFromTheSenderNeverThePerson() throws {
        let send = try #require(WorkspaceTools.all.first { $0.name == "session_send" })
        #expect(send.description.contains("never as the person"))
        #expect(send.description.contains("held for the person"))
        let list = try #require(WorkspaceTools.all.first { $0.name == "session_list" })
        #expect(list.description.contains("Metadata only"))
    }

    // MARK: Through the daemon

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func theDaemonRefusesAnotherSessionsListAndSendAndAHeldAnswer() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        for request in [
            Request.sessionList(SessionListParams(sessionID: rig.other.id)),
            .sessionSend(SessionSendParams(sessionID: rig.other.id, to: rig.mine.id, text: "x")),
            .heldMessageAnswer(HeldMessageAnswerParams(messageID: "m", release: true)),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
    }

    @Test func theListThroughTheDaemonShowsBothSessions() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let session = try await Self.session(rig)
        let digests = try await session.listSessions()
        #expect(Set(digests.sessions.map(\.id)) == [rig.mine.id, rig.other.id])
        #expect(digests.projects?.isEmpty == false, "the daemon names its projects (#1132)")
    }

    @Test func aSendThroughTheDaemonReachesTheOtherSession() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        // Over the hop limit the daemon answers at once, held, without starting the other session's agent.
        await rig.f.manager.setMessageTurnHops(5, for: rig.mine.agents[0].id)
        let sent = try await Self.session(rig).sendSession(to: rig.other.id.description, agent: nil, text: "hello")
        #expect(sent.status == .held)
        #expect(await rig.f.manager.pendingHeldMessages().map(\.excerpt) == ["hello"])
    }

    @Test func aSendWithAMalformedIDIsAToolErrorBeforeTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        await #expect(throws: ToolError.self) { try await Self.session(rig).sendSession(to: "nocolon", agent: nil, text: "x") }
    }

    @Test func aSendToAnUnknownSessionThroughTheDaemonIsAToolError() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let result = await harness.callTool(id: 1, "session_send", arguments: #"{"session": "test:ghost", "text": "x"}"#)
        await harness.finish()
        #expect(result.isError == true)
    }
}

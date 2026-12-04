import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_stop` and `session_archive` (#702, ADR 0012): an agent stops and archives the sessions it created. The daemon
/// admits both only for the caller's own, still-attached children, and an agent's archive is never forced.
@Suite(.timeLimit(.minutes(1))) struct SessionChildToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ name: String, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, name, arguments: arguments)
        await harness.finish()
        return result
    }

    // MARK: Tools over a fake context

    @Test func stopSendsTheChildIDAndSaysSo() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, "session_stop", #"{"session": " test:s-2 "}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("test:s-2") == true)
        #expect(await context.workspaceCalls == [.stop("test:s-2")])
    }

    @Test func archiveSaysTheWorktreeWentWhenNothingKeptIt() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, "session_archive", #"{"session": "test:s-2"}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("worktree") == true && result.text?.contains("kept") == false, "\(result.text ?? "")")
        #expect(await context.workspaceCalls == [.archive("test:s-2")])
    }

    @Test func archiveNamesWhyAWorktreeWasKept() async throws {
        let context = FakeToolContext()
        await context.setArchiveAnswer(ArchivedSession(worktreeKept: "its branch has unmerged commits"))
        let result = await Self.run(context, "session_archive", #"{"session": "test:s-2"}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("kept") == true && result.text?.contains("its branch has unmerged commits") == true, "\(result.text ?? "")")
    }

    @Test(arguments: ["session_stop", "session_archive"])
    func aBadArgumentSendsNothing(tool: String) async throws {
        for arguments in [#"{}"#, #"{"session": ""}"#, #"{"session": 4}"#, #"{"session": "nocolon"}"#, #"{"session": "test:s-2", "force": true}"#] {
            let context = FakeToolContext()
            #expect(await Self.run(context, tool, arguments).isError == true, "\(tool) \(arguments)")
            #expect(await context.workspaceCalls.isEmpty, "\(tool) \(arguments)")
        }
    }

    @Test func aDaemonRefusalIsTheToolErrorText() async throws {
        let context = FakeToolContext()
        await context.fail(with: ToolError("not one of your sessions"))
        for tool in ["session_stop", "session_archive"] {
            let result = await Self.run(context, tool, #"{"session": "test:s-2"}"#)
            #expect(result.isError == true && result.text?.contains("not one of your sessions") == true, "\(tool)")
        }
    }

    @Test func theDescriptionsLimitBothToYourOwnChildren() throws {
        for name in ["session_stop", "session_archive"] {
            let tool = try #require(WorkspaceTools.all.first { $0.name == name })
            #expect(tool.description.contains("you created") || tool.description.contains("your own"), "\(name)")
        }
        let archive = try #require(WorkspaceTools.all.first { $0.name == "session_archive" })
        #expect(archive.description.contains("worktree"))
    }

    // MARK: Through the daemon

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    private static func child(_ rig: Rig, of parent: Session? = nil, worktree: Bool = false) async throws -> Session {
        let parent = parent ?? rig.mine
        return try await rig.f.manager.createSession(
            SessionCreateParams(
                projectID: parent.projectID, name: "child-\(UUID().uuidString.prefix(4))",
                workspace: worktree ? .newWorktree(branch: nil, baseRef: nil) : .root
            ),
            parentID: parent.id
        ).session
    }

    private static func connect(_ rig: Rig) async throws -> DaemonClient {
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        guard case .welcome = response else { throw ToolError("expected welcome, got \(response)") }
        return client
    }

    @Test func theDaemonAdmitsAnOwnChildOnly() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let own = try await Self.child(rig)
        let foreign = try await Self.child(rig, of: rig.other)
        let detached = try await Self.child(rig)
        _ = try await rig.f.manager.detachSession(detached.id)
        let client = try await Self.connect(rig)
        defer { Task { await client.close() } }

        for target in [rig.mine.id, rig.other.id, foreign.id, detached.id] {
            for request in [Request.sessionStop(SessionTarget(sessionID: target)), .sessionArchive(SessionArchiveParams(sessionID: target, removeWorktree: false, force: false))] {
                guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
                #expect(error.message.contains("not allowed for this tool"), "\(request): \(error.message)")
            }
        }
        #expect(await rig.f.store.session(foreign.id)?.status != .archived)
        guard case .session = try await client.request(.sessionStop(SessionTarget(sessionID: own.id))) else { Issue.record("stop of own child refused"); return }
    }

    @Test func theDaemonRefusesAForcedOrStoppingArchiveFromATool() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let own = try await Self.child(rig)
        let client = try await Self.connect(rig)
        defer { Task { await client.close() } }
        for params in [
            SessionArchiveParams(sessionID: own.id, removeWorktree: true, force: true),
            SessionArchiveParams(sessionID: own.id, removeWorktree: true, force: false, stopWork: true),
            // #1268: nor archiving or forcing the child's own children.
            SessionArchiveParams(sessionID: own.id, removeWorktree: true, force: false, children: .archive),
            SessionArchiveParams(sessionID: own.id, removeWorktree: true, force: false, children: .keep, forceChildren: true),
        ] {
            guard case .failure(let error) = try await client.request(.sessionArchive(params)) else { Issue.record("\(params) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
        #expect(await rig.f.store.session(own.id)?.status != .archived)
    }

    @Test func aToolCannotDetachItsChildNorArchiveAfterTheParentIsGone() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let own = try await Self.child(rig)
        let client = try await Self.connect(rig)
        defer { Task { await client.close() } }
        guard case .failure(let error) = try await client.request(.sessionDetach(SessionTarget(sessionID: own.id))) else { Issue.record("detach passed"); return }
        #expect(error.message.contains("not allowed for this tool"))
        #expect(await rig.f.store.session(own.id)?.parentID == rig.mine.id)
    }

    @Test func archivingACleanChildRemovesItsWorktree() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let child = try await Self.child(rig, worktree: true)
        guard case let .worktree(path, _, _, _) = child.workspace else { Issue.record("expected a worktree"); return }
        let answer = try await Self.session(rig).archiveSession(child.id.description)
        #expect(answer.worktreeKept == nil)
        #expect(await rig.f.store.session(child.id)?.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func archivingADirtyChildKeepsItsWorktreeAndSaysWhy() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let child = try await Self.child(rig, worktree: true)
        guard case let .worktree(path, _, _, _) = child.workspace else { Issue.record("expected a worktree"); return }
        try GitFixture.write("scratch\n", to: "scratch.txt", in: URL(fileURLWithPath: path, isDirectory: true))
        let answer = try await Self.session(rig).archiveSession(child.id.description)
        #expect(answer.worktreeKept?.contains("uncommitted") == true, "\(answer)")
        #expect(await rig.f.store.session(child.id)?.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func archivingAnUnmergedChildKeepsItsWorktreeAndSaysWhy() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let child = try await Self.child(rig, worktree: true)
        guard case let .worktree(path, _, _, _) = child.workspace else { Issue.record("expected a worktree"); return }
        try await GitFixture.commitFile("work.txt", in: URL(fileURLWithPath: path, isDirectory: true))
        let answer = try await Self.session(rig).archiveSession(child.id.description)
        #expect(answer.worktreeKept?.contains("unmerged") == true, "\(answer)")
        #expect(await rig.f.store.session(child.id)?.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func archivingAChildWithoutAWorktreeSaysNothingWasKept() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let child = try await Self.child(rig)
        let answer = try await Self.session(rig).archiveSession(child.id.description)
        #expect(answer.worktreeKept == nil)
        #expect(await rig.f.store.session(child.id)?.status == .archived)
    }

    @Test func archivingANonChildIsAToolErrorAndArchivesNothing() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        await #expect(throws: ToolError.self) { try await Self.session(rig).archiveSession(rig.other.id.description) }
        #expect(await rig.f.store.session(rig.other.id)?.status != .archived)
    }

    @Test func stoppingANonChildIsAToolError() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        await #expect(throws: ToolError.self) { try await Self.session(rig).stopSession(rig.other.id.description) }
    }

    @Test func stoppingAnOwnChildThroughTheDaemonSucceeds() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let child = try await Self.child(rig)
        try await Self.session(rig).stopSession(child.id.description)
        #expect(await rig.f.store.session(child.id)?.parentID == rig.mine.id, "a stop leaves the child attached")
    }

    @Test func aMalformedIDIsAToolErrorBeforeTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        await #expect(throws: ToolError.self) { try await Self.session(rig).stopSession("nocolon") }
        await #expect(throws: ToolError.self) { try await Self.session(rig).archiveSession("nocolon") }
    }

    @Test func aToolErrorsCodeIsNotPartOfItsEquality() {
        #expect(ToolError("x", code: .branchUnmerged) == ToolError("x"))
        #expect(ToolError("x") != ToolError("y"))
    }
}

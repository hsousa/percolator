import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSessionNamingTests {
    nonisolated private static let project = Fixtures.project()

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    // MARK: createSession

    @Test(.timeLimit(.minutes(1)))
    func createSendsPromptAndAutoNameAndMirrorsTheSession() async throws {
        var session = Fixtures.session("made", in: Self.project)
        session.namePending = true
        let answer = session
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project])) { request in
            if case .sessionCreate = request { .sessionCreated(SessionCreated(session: answer)) } else { .accepted }
        }
        let created = try await store.createSession(
            projectID: Self.project.id, name: "", prompt: "fix the sync", workspace: .root, accountID: "work", autoName: true
        )
        #expect(created.session == session)
        #expect(created.session.namePending == true)
        #expect(created.promptError == nil)
        #expect(store.session(session.id) == session)
        #expect(link.intents == [
            .sessionCreate(SessionCreateParams(
                projectID: Self.project.id, name: "", workspace: .root, accountID: "work", prompt: "fix the sync", autoName: true
            )),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptErrorIsReturnedWhileTheSessionIsKept() async throws {
        let session = Fixtures.session("made", in: Self.project)
        let failure = ProtocolError(code: .launchFailed, message: "no claude")
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in
            .sessionCreated(SessionCreated(session: session, promptError: failure))
        }
        let created = try await store.createSession(projectID: Self.project.id, name: "n", prompt: "go", workspace: nil)
        #expect(created.promptError == failure)
        #expect(created.session == session)
        #expect(store.session(session.id) == session)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createDoesNotRegressASessionAnEventAlreadyBrought() async throws {
        var newer = Fixtures.session("made", in: Self.project)
        newer.name = "newer"
        let stale = Fixtures.session("made", in: Self.project)
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [newer])) { _ in
            .sessionCreated(SessionCreated(session: stale))
        }
        _ = try await store.createSession(projectID: Self.project.id, name: "n", workspace: nil)
        #expect(store.session(newer.id)?.name == "newer")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createRejectsAnOldDaemonsSessionAnswerAndSurfacesErrors() async {
        let (old, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in .session(Fixtures.session("made", in: Self.project)) }
        await #expect(throws: ClientError.self) { try await old.createSession(projectID: Self.project.id, name: "n", workspace: nil) }
        await old.stop()

        let (failing, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in
            .failure(ProtocolError(code: .branchExists, message: "exists"))
        }
        await #expect(throws: ProtocolError.self) { try await failing.createSession(projectID: Self.project.id, name: "n", workspace: nil) }
        #expect(failing.sessions.isEmpty)
        await failing.stop()
    }

    // MARK: renameSession

    @Test(.timeLimit(.minutes(1)))
    func renameUpsertsTheAnswerBeforeAnyEvent() async throws {
        let session = Fixtures.session("main", in: Self.project)
        var renamed = session
        renamed.name = "Better name"
        let answer = renamed
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [session], seq: 1)) { request in
            if case .sessionRename = request { .session(answer) } else { .accepted }
        }
        let result = try await store.renameSession(session.id, name: "Better name", branch: "better-name")
        #expect(result == renamed)
        #expect(store.session(session.id)?.name == "Better name")
        #expect(link.intents == [.sessionRename(SessionRenameParams(sessionID: session.id, name: "Better name", branch: "better-name"))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func renameAnswerAfterItsOwnEventKeepsOneSessionAndALaterEventWins() async throws {
        let session = Fixtures.session("main", in: Self.project)
        var renamed = session
        renamed.name = "renamed"
        let answer = renamed
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [session], seq: 1)) { request in
            if case .sessionRename = request { .session(answer) } else { .accepted }
        }
        // The event for the rename arrives first (the daemon publishes before it answers), then the answer.
        link.emit(2, .sessionUpserted(renamed))
        await waitUntil { store.session(session.id)?.name == "renamed" }
        try await store.renameSession(session.id, name: "renamed", branch: nil)
        #expect(store.sessions.count(where: { $0.id == session.id }) == 1)
        #expect(store.session(session.id)?.name == "renamed")

        // A later event wins over the earlier answer.
        var later = renamed
        later.name = "later"
        link.emit(3, .sessionUpserted(later))
        await waitUntil { store.session(session.id)?.name == "later" }
        #expect(store.sessions.count(where: { $0.id == session.id }) == 1)
        await store.stop()
    }

    /// The mirror has no revision rule for sessions: an answer is applied on top of whatever is there, even over a newer
    /// event that overtook it; the next event corrects it. Pinned so a change to that is deliberate.
    @Test(.timeLimit(.minutes(1)))
    func aStaleRenameAnswerOverwritesANewerEventUntilTheNextEventCorrectsIt() async throws {
        let session = Fixtures.session("main", in: Self.project)
        var stale = session
        stale.name = "renamed"
        let answer = stale
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [session], seq: 1)) { request in
            if case .sessionRename = request { .session(answer) } else { .accepted }
        }
        var newer = session
        newer.name = "newer"
        link.emit(2, .sessionUpserted(newer))
        await waitUntil { store.session(session.id)?.name == "newer" }
        try await store.renameSession(session.id, name: "renamed", branch: nil)
        #expect(store.session(session.id)?.name == "renamed")
        #expect(store.sessions.count(where: { $0.id == session.id }) == 1)

        link.emit(3, .sessionUpserted(newer))
        await waitUntil { store.session(session.id)?.name == "newer" }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func renameOfAnUnknownSessionReturnsTheAnswerWithoutInsertingIt() async throws {
        let ghost = Fixtures.session("ghost", in: Self.project)
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in .session(ghost) }
        let result = try await store.renameSession(ghost.id, name: "x", branch: nil)
        #expect(result == ghost)
        #expect(store.session(ghost.id) == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [ProtocolError.Code.branchExists, .invalidBranchName, .invalidRequest])
    func aRenameRefusalThrowsTheTypedErrorAndLeavesTheMirror(code: ProtocolError.Code) async {
        let session = Fixtures.session("main", in: Self.project)
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [session], seq: 1)) { _ in
            .failure(ProtocolError(code: code, message: "refused"))
        }
        do {
            try await store.renameSession(session.id, name: "x", branch: "y")
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == code)
        } catch {
            Issue.record("wrong error \(error)")
        }
        #expect(store.session(session.id) == session)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func renameRejectsAnUnexpectedResultKind() async {
        let session = Fixtures.session("main", in: Self.project)
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [session], seq: 1)) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.renameSession(session.id, name: "x", branch: nil) }
        #expect(store.session(session.id) == session)
        await store.stop()
    }

    // MARK: projectBranches

    @Test(.timeLimit(.minutes(1)))
    func projectBranchesDecodesTheListAndDefaultBase() async throws {
        let expected = ProjectBranches(
            branches: [BranchInfo(name: "main", checkedOutIn: "/repo"), BranchInfo(name: "feature")], defaultBase: "origin/main"
        )
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project])) { request in
            if case .projectBranches = request { .branches(expected) } else { .accepted }
        }
        #expect(try await store.projectBranches(Self.project.id) == expected)
        #expect(link.intents == [.projectBranches(ProjectBranchesParams(projectID: Self.project.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func projectBranchesAcceptsAnEmptyList() async throws {
        let (store, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in
            .branches(ProjectBranches(branches: [], defaultBase: "HEAD"))
        }
        let result = try await store.projectBranches(Self.project.id)
        #expect(result.branches.isEmpty)
        #expect(result.defaultBase == "HEAD")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func projectBranchesSurfacesErrorsAndUnexpectedResults() async {
        let (failing, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in
            .failure(ProtocolError(code: .notAGitRepo, message: "not a repo"))
        }
        await #expect(throws: ProtocolError.self) { try await failing.projectBranches(Self.project.id) }
        await failing.stop()

        let (old, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await old.projectBranches(Self.project.id) }
        await old.stop()
    }

    // MARK: previewWorkspace

    @Test(.timeLimit(.minutes(1)))
    func previewPassesThePrompt() async throws {
        let expected = WorkspacePreview(kind: .worktree, branch: "fix-sync", directoryName: "fix-sync")
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in .workspacePreview(expected) }
        let preview = try await store.previewWorkspace(
            projectID: Self.project.id, name: "", prompt: "fix the sync", workspace: .newWorktree(branch: nil, baseRef: nil)
        )
        #expect(preview == expected)
        #expect(link.intents == [
            .sessionPreviewWorkspace(SessionPreviewParams(
                projectID: Self.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "fix the sync"
            )),
        ])
        await store.stop()
    }
}

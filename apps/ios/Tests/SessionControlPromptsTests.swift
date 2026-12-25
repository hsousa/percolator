import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import PercolatorCompanion

/// The scene's Archive and Remove Project questions (#439): which one waits to show, and which drop with what they ask
/// about (as the Mac's `clearHostState`/`projectsChanged` drop its dialogs).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionControlPromptsTests {
    static let studio = HostRef.remote("studio")
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))

    static func asking() -> SessionControlPrompts {
        let prompts = SessionControlPrompts()
        let child = ArchiveChild(sessionID: SessionID(host: host, local: "c"), name: "helper", losses: [.uncommitted])
        prompts.queued = .init(session: session, host: studio, refusal: nil, queuedPrompt: QueuedArchivePrompt(sessionName: "s"))
        prompts.queuedChildren = .init(
            session: session, host: studio, refusal: nil, queuedPrompt: QueuedArchivePrompt(sessionName: "s", children: [child]))
        prompts.children = .init(session: session, host: studio, refusal: nil,
                                 childPrompt: ChildArchivePrompt(.unfinishedChildren, parentName: "s", children: [child]))
        prompts.childLosses = .init(session: session, host: studio, refusal: nil,
                                    childPrompt: ChildArchivePrompt(.childrenWouldLoseWork, parentName: "s", children: [child]))
        prompts.runningWork = .init(session: session, host: studio, refusal: nil)
        prompts.uncommitted = .init(session: session, host: studio, refusal: ArchiveRefusal(.uncommittedChanges, session: session))
        prompts.removeProject = .init(confirmation: RemoveProjectConfirmation(project: project, sessions: []), host: studio)
        prompts.kept = RemoveProjectKept(projectName: "demo", worktrees: [KeptWorktree(path: "/w", reason: .dirty)])
        return prompts
    }

    @Test func theyWaitToShowOneAtATimeInOrder() {
        let prompts = Self.asking()
        #expect(prompts.pending == .queued)
        prompts.queued = nil
        #expect(prompts.pending == .queuedChildren)
        prompts.queuedChildren = nil
        #expect(prompts.pending == .children)
        prompts.children = nil
        #expect(prompts.pending == .childLosses)
        prompts.childLosses = nil
        #expect(prompts.pending == .runningWork)
        prompts.runningWork = nil
        #expect(prompts.pending == .uncommitted)
        prompts.uncommitted = nil
        #expect(prompts.pending == .removeProject)
        prompts.removeProject = nil
        #expect(prompts.pending == .kept)
        prompts.kept = nil
        #expect(prompts.pending == nil)
        #expect(!prompts.isPresenting)
    }

    @Test func whileTheHostIsLiveAndHasThemTheyStay() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: [Self.session.id], projects: [Self.project.id])
        #expect(prompts.pending == .queued && prompts.queuedChildren != nil && prompts.children != nil)
        #expect(prompts.childLosses != nil && prompts.runningWork != nil)
        #expect(prompts.uncommitted != nil && prompts.removeProject != nil && prompts.kept != nil)
    }

    @Test func notConnectedKeepsThemNothingIsKnownGone() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: nil, projects: nil)
        #expect(prompts.runningWork != nil && prompts.uncommitted != nil && prompts.removeProject != nil)
        #expect(prompts.children != nil && prompts.childLosses != nil && prompts.queued != nil && prompts.queuedChildren != nil)
    }

    @Test func aGoneSessionOrProjectDropsItsQuestion() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: [], projects: [Self.project.id])
        #expect(prompts.runningWork == nil && prompts.uncommitted == nil && prompts.queued == nil && prompts.queuedChildren == nil)
        #expect(prompts.children == nil && prompts.childLosses == nil)
        #expect(prompts.removeProject != nil)
        prompts.reconcile(shown: Self.studio, sessions: [], projects: [])
        #expect(prompts.removeProject == nil)
        #expect(prompts.kept != nil, "what was kept is told whatever")
    }

    @Test func anotherHostShownDropsEveryQuestion() {
        let prompts = Self.asking()
        prompts.reconcile(shown: .remote("other"), sessions: [Self.session.id], projects: [Self.project.id])
        #expect(prompts.runningWork == nil && prompts.uncommitted == nil && prompts.removeProject == nil)
        #expect(prompts.queued == nil && prompts.queuedChildren == nil)
        #expect(prompts.children == nil && prompts.childLosses == nil)
        #expect(prompts.kept != nil)
    }

    /// #1270: each refusal `ArchiveFlow` asks about sets its question, carrying the request so far (answers accumulate).
    @Test func aRefusalAsksItsQuestionWithTheRequestSoFar() throws {
        var flow = ArchiveFlow(sessionID: Self.session.id)
        flow.apply(.archiveChildren)
        let child = ArchiveChild(sessionID: SessionID(host: Self.host, local: "c"), name: "helper", losses: [.uncommitted])
        let refusals: [(ProtocolError, SessionControlPrompts.Kind)] = [
            (ProtocolError(code: .hasChildren, message: "", children: [child]), .children),
            (ProtocolError(code: .childrenWouldLoseWork, message: "", children: [child]), .childLosses),
            (ProtocolError(code: .workRunning, message: ""), .runningWork),
            (ProtocolError(code: .workspaceDirty, message: ""), .uncommitted),
            (ProtocolError(code: .branchUnmerged, message: ""), .uncommitted),
        ]
        for (error, kind) in refusals {
            let prompts = SessionControlPrompts()
            let question = try #require(ArchiveFlow.question(for: error, sessionName: Self.session.name))
            prompts.ask(question, about: Self.session, on: Self.studio, flow: flow, error: error)
            #expect(prompts.pending == kind)
            let asked = try #require(prompts.children ?? prompts.childLosses ?? prompts.runningWork ?? prompts.uncommitted)
            #expect(asked.flow == flow && asked.host == Self.studio && asked.session.id == Self.session.id)
            switch kind {
            case .children, .childLosses: #expect(asked.childPrompt?.children == [child] && asked.refusal == nil)
            case .uncommitted: #expect(asked.refusal == ArchiveRefusal(error, session: Self.session))
            default: #expect(asked.refusal == nil && asked.childPrompt == nil)
            }
        }
    }

    /// #1270: while a question about a session is up, a fresh Archive of it sends nothing (it would replace the question
    /// and the answers its request carries); another session's question doesn't count.
    @Test func aQuestionUpAboutASessionHoldsItsFreshArchive() {
        for kind in [SessionControlPrompts.Kind.queued, .queuedChildren, .children, .childLosses, .runningWork, .uncommitted] {
            let prompts = SessionControlPrompts()
            #expect(!prompts.asks(about: Self.session.id))
            let archive = SessionControlPrompts.Archive(session: Self.session, host: Self.studio, refusal: nil)
            switch kind {
            case .queued: prompts.queued = archive
            case .queuedChildren: prompts.queuedChildren = archive
            case .children: prompts.children = archive
            case .childLosses: prompts.childLosses = archive
            case .runningWork: prompts.runningWork = archive
            default: prompts.uncommitted = archive
            }
            #expect(prompts.asks(about: Self.session.id))
            #expect(!prompts.asks(about: SessionID(host: Self.host, local: "other")))
        }
    }

    /// #1593: a queued session's refusal asks about its own work or its children's, each its own alert, with the Mac's ids.
    @Test func aQueuedSessionsRefusalAsksAboutItsOwnWorkOrItsChildrens() throws {
        let flow = ArchiveFlow(sessionID: Self.session.id)
        let child = ArchiveChild(sessionID: SessionID(host: Self.host, local: "c"), name: "helper")
        for children in [nil, [child]] {
            let error = ProtocolError(code: .sessionQueued, message: "", children: children)
            let prompt = try #require(flow.queuedPrompt(for: error, sessionName: "s", landing: nil))
            let prompts = SessionControlPrompts()
            prompts.ask(prompt, about: Self.session, on: Self.studio, flow: flow)
            #expect(prompts.pending == (children == nil ? .queued : .queuedChildren))
            let asked = try #require(prompts.queued ?? prompts.queuedChildren)
            #expect(asked.queuedPrompt == prompt && asked.flow == flow && asked.host == Self.studio)
        }
        #expect(QueuedArchivePrompt(sessionName: "s").buttons.map(SessionControlPrompts.queuedButtonID) == [
            "archive-queued-when-landed", "archive-queued-remove", "archive-queued-cancel",
        ])
    }

    /// #1270: an answer adds to the request it carries; the earlier answers stay.
    @Test func anAnswerAddsToTheRequestItCarries() {
        var flow = ArchiveFlow(sessionID: Self.session.id)
        flow.apply(.archiveChildren)
        let asked = SessionControlPrompts.Archive(session: Self.session, host: Self.studio, flow: flow, refusal: nil)
        let next = asked.answered(.discardChildrenWork)
        #expect(next.params.children == .archive && next.params.forceChildren == true)
        #expect(next.params.ifIdle == true, "the parent's own questions are still to ask")
        #expect(asked.flow == flow, "the question's request is unchanged")
    }

    /// #1270: an alert button's id names its kind and answer (UI tests tap them).
    @Test func childButtonsHaveIDsByKindAndAnswer() {
        let ask = ChildArchivePrompt(.unfinishedChildren, parentName: "p", children: [])
        #expect(ask.buttons.map(SessionControlPrompts.buttonID(of: .children)) == [
            "archive-children-keep", "archive-children-archive", "archive-children-cancel",
        ])
        let losses = ChildArchivePrompt(.childrenWouldLoseWork, parentName: "p", children: [])
        #expect(losses.buttons.map(SessionControlPrompts.buttonID(of: .childLosses)) == [
            "archive-child-losses-discard", "archive-child-losses-cancel",
        ])
    }
}

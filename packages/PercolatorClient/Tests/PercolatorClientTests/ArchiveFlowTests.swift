import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1268: the archive questions both apps ask, and how each answer builds the next `session.archive`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ArchiveFlowTests {
    nonisolated static let parent = SessionID(host: HostID(rawValue: "h"), local: "p")
    nonisolated static let childA = ArchiveChild(sessionID: SessionID(host: HostID(rawValue: "h"), local: "a"), name: "Fix flake")
    nonisolated static let childB = ArchiveChild(sessionID: SessionID(host: HostID(rawValue: "h"), local: "b"), name: "Docs")

    @Test func theFirstRequestArchivesUnaskedAndAsksAboutChildren() {
        let flow = ArchiveFlow(sessionID: Self.parent)
        #expect(flow.params == SessionArchiveParams(sessionID: Self.parent, removeWorktree: false, force: false, ifIdle: true))
        #expect(flow.params.children == nil && flow.params.forceChildren == nil)
    }

    @Test func eachRefusalIsItsQuestionAndOtherErrorsAreNone() throws {
        let has = ProtocolError(code: .hasChildren, message: "m", children: [Self.childA])
        #expect(ArchiveFlow.question(for: has, sessionName: "Epic") == .children(ChildArchivePrompt(.unfinishedChildren, parentName: "Epic", children: [Self.childA])))
        let lose = ProtocolError(code: .childrenWouldLoseWork, message: "m", children: [Self.childB])
        #expect(ArchiveFlow.question(for: lose, sessionName: "Epic") == .childLosses(ChildArchivePrompt(.childrenWouldLoseWork, parentName: "Epic", children: [Self.childB])))
        #expect(ArchiveFlow.question(for: ProtocolError(code: .workRunning, message: "m"), sessionName: "Epic") == .runningWork)
        #expect(ArchiveFlow.question(for: ProtocolError(code: .workspaceDirty, message: "m"), sessionName: "Epic") == .parentLosses(.workspaceDirty))
        #expect(ArchiveFlow.question(for: ProtocolError(code: .branchUnmerged, message: "m"), sessionName: "Epic") == .parentLosses(.branchUnmerged))
        #expect(ArchiveFlow.question(for: ProtocolError(code: .sessionBusy, message: "m"), sessionName: "Epic") == nil)
        #expect(ArchiveFlow.question(for: ClientError.unexpectedResponse, sessionName: "Epic") == nil)
        // A refusal whose list didn't decode still asks, with no lines.
        guard case .children(let prompt) = ArchiveFlow.question(for: ProtocolError(code: .hasChildren, message: "m"), sessionName: "Epic") else {
            Issue.record("not a children question")
            return
        }
        #expect(prompt.children.isEmpty && prompt.childLines.isEmpty)
    }

    @Test func answersAccumulateOnTheSameRequest() {
        var flow = ArchiveFlow(sessionID: Self.parent)
        flow.apply(.archiveChildren)
        #expect(flow.params.children == .archive && flow.params.forceChildren == nil && flow.params.ifIdle == true)
        flow.apply(.discardChildrenWork)
        #expect(flow.params.children == .archive && flow.params.forceChildren == true)
        flow.apply(.stopWork)
        #expect(flow.params.stopWork == true && flow.params.ifIdle == nil && flow.params.forceChildren == true)
        flow.apply(.force)
        #expect(flow.params.force && flow.params.children == .archive && flow.params.stopWork == true)
        #expect(flow.params.removeWorktree == false)
    }

    @Test func keepRunningNeverForcesTheChildren() {
        var flow = ArchiveFlow(sessionID: Self.parent)
        flow.apply(.discardChildrenWork)
        flow.apply(.keepChildren)
        #expect(flow.params.children == .keep && flow.params.forceChildren == nil)
        flow.apply(.force)
        #expect(flow.params.forceChildren == nil, "the parent's force never implies the children's")
    }

    @Test func theFirstAlertListsTheChildrenWithKeepArchiveCancel() {
        let one = ChildArchivePrompt(.unfinishedChildren, parentName: "Epic", children: [Self.childA])
        #expect(one.title == "“Epic” has a child session that hasn't finished")
        #expect(one.childLines == ["Fix flake"])
        #expect(one.message.hasSuffix("\n\nFix flake"))
        #expect(one.message.contains("stops their work"))
        #expect(one.buttons.map(\.answer) == [.keepChildren, .archiveChildren, nil])
        #expect(one.buttons.map(\.role) == [.plain, .destructive, .cancel])
        #expect(one.buttons.map(\.label) == ["Keep Running", "Archive Them", "Cancel"])
        let two = ChildArchivePrompt(.unfinishedChildren, parentName: "Epic", children: [Self.childA, Self.childB])
        #expect(two.title == "“Epic” has child sessions that haven't finished")
        #expect(two.childLines == ["Fix flake", "Docs"])
    }

    @Test func theSecondAlertNamesEachChildsLossesAndIsDestructive() {
        let losing = ArchiveChild(sessionID: Self.childA.sessionID, name: "Fix flake", losses: [.unmergedBranch, .uncommitted, .working])
        let prompt = ChildArchivePrompt(.childrenWouldLoseWork, parentName: "Epic", children: [losing])
        #expect(prompt.title == "Archiving the child sessions would lose work")
        #expect(prompt.childLines == ["Fix flake: commits that aren't merged, uncommitted changes, work in progress"])
        #expect(prompt.message.contains("can't be undone"))
        #expect(prompt.message.hasSuffix(prompt.childLines[0]))
        #expect(prompt.buttons.map(\.answer) == [.discardChildrenWork, nil])
        #expect(prompt.buttons.map(\.role) == [.destructive, .cancel])
        #expect(prompt.buttons.map(\.label) == ["Discard and Archive", "Cancel"])
    }

    /// The whole sequence against a scripted daemon: each refusal's answer is resent with the earlier ones.
    @Test func aRefusedArchiveIsResentWithEveryAnswerSoFar() async throws {
        let session = Fixtures.session("epic", in: Fixtures.project())
        var draft = session
        draft.status = .archived
        let archived = draft
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Fixtures.project()], sessions: [session])) { request in
            guard case .sessionArchive(let params) = request else { return .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
            if params.children == nil { return .failure(ProtocolError(code: .hasChildren, message: "m", children: [Self.childA])) }
            if params.forceChildren != true {
                return .failure(ProtocolError(code: .childrenWouldLoseWork, message: "m", children: [Self.childA]))
            }
            if params.stopWork != true { return .failure(ProtocolError(code: .workRunning, message: "m")) }
            return .session(archived)
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        var flow = ArchiveFlow(sessionID: session.id)
        var questions: [ArchiveFlow.Question] = []
        var result: Session?
        for _ in 0..<4 {
            do {
                result = try await store.archiveSession(flow.params)
                break
            } catch {
                let question = try #require(ArchiveFlow.question(for: error, sessionName: session.name))
                questions.append(question)
                switch question {
                case .children: flow.apply(.archiveChildren)
                case .childLosses: flow.apply(.discardChildrenWork)
                case .runningWork: flow.apply(.stopWork)
                case .parentLosses: flow.apply(.force)
                }
            }
        }
        #expect(result == archived)
        #expect(questions.count == 3)
        let sent = link.intents.compactMap { intent -> SessionArchiveParams? in
            if case .sessionArchive(let params) = intent { return params }
            return nil
        }
        #expect(sent.map(\.children) == [nil, .archive, .archive, .archive])
        #expect(sent.last == SessionArchiveParams(
            sessionID: session.id, removeWorktree: false, force: false, stopWork: true, children: .archive, forceChildren: true
        ))
        await store.stop()
    }
}

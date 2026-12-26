import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's mirror of the projects' merge queues (#1591): Welcome and `mergeQueue.updated` only.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreMergeQueueTests {
    private static let project = Fixtures.project("p"), other = Fixtures.project("q")
    private static let session = SessionID(host: Fixtures.host, local: "s-x")
    private static let at = Date(timeIntervalSince1970: 1000)

    private static func landing(_ id: String, _ state: QueuedLanding.State = .waiting) -> QueuedLanding {
        QueuedLanding(id: id, sessionID: session, commit: "c", state: state, submittedAt: at)
    }

    private static func request(
        _ id: String = "r", configured: Bool = false, landed: String? = nil, at date: Date = at
    ) -> MergeQueueConsentRequest {
        MergeQueueConsentRequest(
            id: id, destination: MergeQueueDestination(remote: "origin", url: "u", branch: "main"), verify: "make", isConfigured: configured,
            landed: landed, sessionID: session, requestedAt: date)
    }

    private static func welcome(_ queues: [ProjectMergeQueue], projects: [Project] = [project, other]) -> Welcome {
        Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: projects, sessions: [], mergeQueues: queues), seq: 0)
    }

    private func connected(
        _ link: ScriptedLink, _ connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate()
    ) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theWelcomeSeedsThemAndEventsReplaceThem() async {
        let link = ScriptedLink(welcome: Self.welcome([ProjectMergeQueue(projectID: Self.project.id, entries: [Self.landing("a")])]))
        let store = await connected(link)
        #expect(store.supportsMergeQueue && store.supportsProjectFolderUpdate)
        #expect(store.mergeQueue(of: Self.project.id)?.entries.map(\.id) == ["a"] && store.mergeQueue(of: Self.other.id) == nil)
        let late = Self.request("late", at: Self.at.addingTimeInterval(5))
        link.emit(1, .mergeQueueUpdated(ProjectMergeQueue(projectID: Self.project.id, request: late, recent: [Self.landing("a", .landed)])))
        link.emit(2, .mergeQueueUpdated(ProjectMergeQueue(projectID: Self.other.id, request: Self.request("early"))))
        await waitUntil { store.mergeQueues.count == 2 }
        #expect(store.mergeQueue(of: Self.project.id)?.entries.isEmpty == true)
        #expect(store.mergeQueueConsentRequests.map(\.request.id) == ["early", "late"])
        #expect(store.mergeQueueConsentRequests.map(\.project) == [Self.other.id, Self.project.id])
        await store.stop()
    }

    /// What both apps hide the queue by on a host that predates it (#1593).
    @Test func aHostFromBeforeTheQueueHasNone() async {
        var welcome = Self.welcome([])
        welcome.protocolVersion = 234
        let store = await connected(ScriptedLink(welcome: welcome))
        #expect(!store.supportsMergeQueue && !store.supportsProjectFolderUpdate)
        #expect(store.mergeQueues.isEmpty && store.mergeQueueConsentRequests.isEmpty)
        #expect(store.queuedLanding(of: Self.session) == nil)
        await store.stop()
    }

    /// #1598: a host whose projects don't say how work lands gets no such rows.
    @Test func howWorkLandsNeedsAHostThatKnowsIt() async {
        for (version, supported) in [(ProtocolVersion.landing - 1, false), (ProtocolVersion.landing, true)] {
            var welcome = Self.welcome([])
            welcome.protocolVersion = version
            let store = await connected(ScriptedLink(welcome: welcome))
            #expect(store.supportsLanding == supported)
            await store.stop()
        }
    }

    @Test func theAnswerSaysHowWorkLandsAndForWhom() async throws {
        let link = ScriptedLink(welcome: Self.welcome([]), responder: { _ in .accepted })
        let store = await connected(link)
        let id = Self.project.id
        let pending = PendingMergeConsent(projectID: id, projectName: "p", request: Self.request(landed: "deploy"))
        try await store.answerMergeConsent(pending, .allow(verify: nil, method: .pullRequest, shares: true))
        try await store.answerMergeConsent(pending, .allow(verify: "make"))
        #expect(link.intents.filter { $0.method.hasPrefix("mergeQueue.") } == [
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(
                projectID: id, requestID: "r", allow: true, landed: "deploy", method: .pullRequest, shares: true)),
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: id, requestID: "r", allow: true, verify: "make", landed: "deploy")),
        ])
        await store.stop()
    }

    @Test func aSessionsLandingIsTheOneInTheQueueElseItsNewest() async {
        let session = Fixtures.session("x", in: Self.project)
        let link = ScriptedLink(welcome: Self.welcome([
            ProjectMergeQueue(projectID: Self.project.id, entries: [Self.landing("live")], recent: [Self.landing("old", .returned)]),
        ]))
        let store = await connected(link)
        #expect(store.landing(of: session)?.id == "live")
        link.emit(1, .mergeQueueUpdated(ProjectMergeQueue(projectID: Self.project.id, recent: [Self.landing("new", .landed), Self.landing("old", .returned)])))
        await waitUntil { store.landing(of: session)?.id == "new" }
        #expect(store.landing(of: session)?.id == "new")
        await store.stop()
    }

    /// A project's queue goes with it, and an event its removal overtook brings nothing back.
    @Test func aRemovedProjectsQueueIsDropped() async {
        let queue = ProjectMergeQueue(projectID: Self.project.id, entries: [Self.landing("a")])
        let link = ScriptedLink(welcome: Self.welcome([queue]))
        let store = await connected(link)
        link.emit(1, .projectRemoved(ProjectRemoved(projectID: Self.project.id)))
        await waitUntil { store.mergeQueues.isEmpty }
        link.emit(2, .mergeQueueUpdated(queue))
        link.emit(3, .mergeQueueUpdated(ProjectMergeQueue(projectID: Self.other.id)))
        await waitUntil { !store.mergeQueues.isEmpty }
        #expect(Array(store.mergeQueues.keys) == [Self.other.id])
        await store.stop()
    }

    @Test func aReconnectTakesTheNewWelcomes() async {
        let first = ScriptedLink(welcome: Self.welcome([ProjectMergeQueue(projectID: Self.project.id)]))
        let connector = ScriptedConnector(), gate = SleepGate()
        let store = await connected(first, connector, gate: gate)
        #expect(!store.mergeQueues.isEmpty)
        connector.enqueue(ScriptedLink(welcome: Self.welcome([])))
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.mergeQueues.isEmpty)
        await store.stop()
    }

    @Test func eachActionSendsItsRequest() async throws {
        let log = MergeQueueLog(parts: [.init(name: "verify", text: "ok")])
        let link = ScriptedLink(welcome: Self.welcome([]), responder: { request in
            switch request {
            case .mergeQueueLog: .mergeQueueLog(log)
            case .mergeQueueRemove: .mergeQueueTicket(MergeQueueTicket(landing: nil))
            default: .accepted
            }
        })
        let store = await connected(link)
        let id = Self.project.id
        try await store.pauseMergeQueue(id)
        try await store.resumeMergeQueue(id)
        try await store.removeFromMergeQueue(Self.landing("a"))
        #expect(try await store.mergeQueueLog(id, entry: "a") == log)
        #expect(try await store.mergeQueueLog(id) == log)
        try await store.allowMergeQueue(id, request: Self.request(), verify: "make fast")
        // Emptied by the person: without checks. The configured command isn't theirs to change here.
        try await store.allowMergeQueue(id, request: Self.request(), verify: " \n")
        try await store.allowMergeQueue(id, request: Self.request(configured: true), verify: nil)
        // What the branch runs after landing goes back as it was shown (#1600).
        try await store.allowMergeQueue(id, request: Self.request(landed: "deploy"), verify: "make")
        try await store.declineMergeQueue(id, request: Self.request())
        try await store.forgetMergeQueueConsent(id)
        try await store.setArchiveWhenLanded(Self.session, true)
        try await store.updateProjectFolder(id)
        try await store.updateProjectFolder(id, force: true)
        let target = ProjectTarget(projectID: id)
        func answer(_ allow: Bool, _ verify: String?, landed: String? = nil) -> Request {
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: id, requestID: "r", allow: allow, verify: verify, landed: landed))
        }
        #expect(link.intents.filter { $0.method.hasPrefix("mergeQueue.") } == [
            .mergeQueuePause(target), .mergeQueueResume(target), .mergeQueueRemove(MergeQueueRemoveParams(sessionID: Self.session, entryID: "a")),
            .mergeQueueLog(MergeQueueLogParams(projectID: id, entryID: "a")), .mergeQueueLog(MergeQueueLogParams(projectID: id)),
            answer(true, "make fast"), answer(true, nil), answer(true, "make"),
            answer(true, "make", landed: "deploy"), answer(false, nil), .mergeQueueForgetConsent(target),
            .mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: Self.session, archives: true)),
            .mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: id)), .mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: id, force: true)),
        ])
        #expect(store.mergeQueues.isEmpty)
        await store.stop()
    }

    @Test func aRefusalOrAnotherAnswerIsThrown() async {
        let refusing = ScriptedLink(welcome: Self.welcome([]), responder: { _ in .failure(ProtocolError(code: .notFound, message: "gone")) })
        let store = await connected(refusing)
        await #expect(throws: ProtocolError.self) { try await store.resumeMergeQueue(Self.project.id) }
        await store.stop()
        let odd = ScriptedLink(welcome: Self.welcome([]), responder: { _ in .vmImage(VMImageState()) })
        let second = await connected(odd)
        await #expect(throws: ClientError.self) { try await second.pauseMergeQueue(Self.project.id) }
        await #expect(throws: ClientError.self) { _ = try await second.mergeQueueLog(Self.project.id) }
        await #expect(throws: ClientError.self) { try await second.removeFromMergeQueue(Self.landing("a")) }
        await second.stop()
    }

    /// #1593: what a row shows may have left the queue meanwhile: no error then, any other refusal is one.
    @Test func removingWhatALineShowsForgivesOnlyWorkThatLeft() async throws {
        for code in [ProtocolError.Code.notFound, .sessionBusy] {
            let queue = ProjectMergeQueue(projectID: Self.project.id, entries: [Self.landing("a")])
            let link = ScriptedLink(welcome: Self.welcome([queue]), responder: { _ in .failure(ProtocolError(code: code, message: "no")) })
            let store = await connected(link)
            let shown = try #require(store.queuedLanding(of: Self.session))
            if code == .notFound {
                try await store.removeFromMergeQueue(shown)
            } else {
                await #expect(throws: ProtocolError.self) { try await store.removeFromMergeQueue(shown) }
            }
            #expect(link.intents.contains(.mergeQueueRemove(MergeQueueRemoveParams(sessionID: Self.session, entryID: "a"))))
            await store.stop()
        }
    }

    /// #534: a remote host's strings are cleaned as they reach the store; a command keeps its lines and its length.
    @Test func aRemoteHostsStringsAreCleaned() {
        func queue(_ bad: String, _ long: String) -> ProjectMergeQueue {
            let destination = MergeQueueDestination(remote: "o\(bad)", url: "u\(bad)", branch: "m\(bad)")
            let consent = MergeQueueConsent(destination: destination, verify: "v\(bad)", landed: "l\(bad)", approvedAt: Self.at)
            let landing = QueuedLanding(
                id: "a", sessionID: Self.session, commit: "c\(bad)", landedCommit: "d\(bad)", state: .returned, summary: "s\(bad)", submittedAt: Self.at,
                failure: .init(kind: .verify, message: "f\(bad)"), notice: "n\(bad)")
            var shared = MergeQueueCommands(verify: "a\(bad)", landed: "b\(bad)")
            shared.updatesProjectFolder = false
            return ProjectMergeQueue(
                projectID: Self.project.id, pause: MergeQueuePauseInfo(reason: .remote, message: "p\(bad)", output: "x\n\(bad)y", at: Self.at), consent: consent,
                request: MergeQueueConsentRequest(
                    id: "r", destination: destination, verify: long + bad + "\n\tend", landed: long + bad, replaces: consent, sessionID: Self.session,
                    requestedAt: Self.at),
                entries: [landing], recent: [landing], shared: shared,
                folder: ProjectFolderStatus(behind: 2, reason: .otherBranch, detail: "d\(bad)", hookFailure: "h\(bad)"))
        }
        let long = String(repeating: "a", count: 1900)
        let dirty = queue("\u{202E}\u{1B}", long), clean = queue("", long)
        #expect(RemoteNames.clean(Self.welcome([dirty])).snapshot.mergeQueues == [clean])
        #expect(RemoteNames.clean(Event.mergeQueueUpdated(dirty)) == .mergeQueueUpdated(clean))
        let log = MergeQueueLog(parts: [.init(name: "verify\u{202E}", text: "a\u{1B}\nb", isCut: true)])
        #expect(RemoteNames.clean(Response.mergeQueueLog(log)) == .mergeQueueLog(MergeQueueLog(parts: [.init(name: "verify", text: "a\nb", isCut: true)])))
        func summary(_ bad: String) -> LandingSummary {
            LandingSummary(
                projectID: Self.project.id, entryID: "a", state: .returned, branch: "m\(bad)", commit: "c\(bad)", base: "b\(bad)",
                steps: [.init(kind: .checks, state: .failed, command: "make\(bad)\ntest", startedAt: Self.at)],
                builds: [.init(id: "j", step: .checks, label: "swift\(bad)", state: .failed)], buildCount: 3,
                commits: [.init(id: "1\(bad)", title: "t\(bad)")], newCommits: [.init(id: "2\(bad)", title: "n\(bad)")], newCommitCount: 1,
                waitSeconds: 3, failure: .init(kind: .verify, message: "f\(bad)"), notice: "o\(bad)")
        }
        #expect(RemoteNames.clean(Response.mergeQueueLog(MergeQueueLog(parts: [], summary: summary("\u{202E}\u{1B}"))))
            == .mergeQueueLog(MergeQueueLog(parts: [], summary: summary(""))))
    }
}

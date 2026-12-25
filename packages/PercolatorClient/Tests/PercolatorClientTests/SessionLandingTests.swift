import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// What a session shows of its project's merge queue (#1592).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionLandingTests {
    private static let project = Fixtures.project("p")
    private static let at = Date(timeIntervalSince1970: 1000)
    private static let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")

    private static func id(_ name: String) -> SessionID { SessionID(host: Fixtures.host, local: name) }

    private static func entry(
        _ id: String, _ session: String, _ state: QueuedLanding.State = .waiting, held: Bool = false, archives: Bool = false
    ) -> QueuedLanding {
        QueuedLanding(
            id: id, sessionID: Self.id(session), commit: "c", state: state, awaitsConsent: held, archivesSession: archives, submittedAt: at,
            startedAt: state == .waiting ? nil : at)
    }

    private static func queue(_ entries: [QueuedLanding], paused: Bool = false, request: MergeQueueConsentRequest? = nil) -> ProjectMergeQueue {
        ProjectMergeQueue(
            projectID: project.id, pause: paused ? MergeQueuePauseInfo(reason: .person, message: "Paused", at: at) : nil,
            consent: MergeQueueConsent(destination: main, verify: "make", approvedAt: at), request: request, entries: entries)
    }

    private static func request(_ id: String, _ session: String, branch: String = "trunk") -> MergeQueueConsentRequest {
        MergeQueueConsentRequest(
            id: id, destination: MergeQueueDestination(remote: "origin", url: "u", branch: branch), verify: "make", sessionID: Self.id(session), requestedAt: at)
    }

    @Test func placesCountTheRunningOneAndSkipHeldOnes() throws {
        let entries = [Self.entry("a", "a", .verifying), Self.entry("h", "h", held: true), Self.entry("b", "b", archives: true)]
        let queue = Self.queue(entries, paused: true, request: Self.request("r", "h"))
        let shown = entries.compactMap { SessionLanding($0, in: queue) }
        #expect(shown.map(\.phase) == [.verifying, .needsApproval, .waiting(place: 2)])
        #expect(shown.map(\.branch) == ["main", "trunk", "main"], "a held one names the branch it asks for")
        #expect(shown.map(\.isRunning) == [false, false, false], "nothing is landed while the queue is paused")
        #expect(shown.map(\.hasLog) == [true, false, false])
        #expect(shown.map(\.archivesSession) == [false, false, true])
        #expect(shown.filter(\.isPaused).count == 3)
        #expect(shown.allSatisfy { $0.pause?.message == nil && $0.pause?.isProblem == false }, "the person's own pause is no problem")
        var broken = queue
        broken.pause = MergeQueuePauseInfo(reason: .remote, message: "Couldn't read the remote", at: Self.at)
        let pause = try #require(SessionLanding(entries[2], in: broken)?.pause)
        #expect(pause.message == "Couldn't read the remote" && pause.isProblem)
    }

    /// Held while the daemon can't read how the project lands: there is nothing to approve, so nothing asks for it.
    @Test func aHoldWithoutARequestAsksForNothing() {
        let queue = Self.queue([Self.entry("h", "h", held: true)])
        let landing = SessionLanding(queue.entries[0], in: queue)
        #expect(landing?.phase == .held && landing?.isRunning == false && landing?.canRemove == true)
        #expect(store([queue]).landingApprovals.isEmpty)
    }

    @Test(arguments: [QueuedLanding.State.landed, .returned, .removed])
    func whatLeftTheQueueShowsNothing(_ state: QueuedLanding.State) {
        let entry = Self.entry("a", "a", state)
        #expect(SessionLanding(entry, in: Self.queue([])) == nil)
    }

    @Test func onlyAStartedPushCantBeRemoved() {
        for state in [QueuedLanding.State.waiting, .rebasing, .verifying, .pushing] {
            let entry = Self.entry("a", "a", state)
            #expect(SessionLanding(entry, in: Self.queue([entry]))?.canRemove == (state != .pushing))
        }
    }

    /// A push the paused queue can't settle waits for the person like the rest.
    @Test func nothingIsBeingLandedInAPausedQueue() throws {
        let entry = Self.entry("a", "a", .pushing)
        #expect(try #require(SessionLanding(entry, in: Self.queue([entry]))).isRunning)
        let stuck = try #require(SessionLanding(entry, in: Self.queue([entry], paused: true)))
        #expect(!stuck.isRunning && stuck.phase == .pushing && !stuck.canRemove)
    }

    private func store(_ queues: [ProjectMergeQueue]) -> DaemonStore {
        let store = DaemonStore(connector: ScriptedConnector())
        store.mergeQueues = Dictionary(uniqueKeysWithValues: queues.map { ($0.projectID, $0) })
        return store
    }

    @Test func aSessionShowsItsPushingEntryBeforeTheOneBehindIt() {
        let store = store([Self.queue([Self.entry("one", "a", .pushing), Self.entry("two", "a")])])
        #expect(store.queuedLanding(of: Self.id("a"))?.id == "one")
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("two", "a")])]
        #expect(store.queuedLanding(of: Self.id("a"))?.id == "two")
        store.mergeQueues = [:]
        #expect(store.queuedLanding(of: Self.id("a")) == nil)
    }

    /// The sidebar follows this set (#1604): only a hold that starts or ends wakes it.
    @Test func theHeldSessionsAreKeptApart() {
        let store = store([Self.queue([Self.entry("a", "a", held: true), Self.entry("b", "b")], request: Self.request("r", "a"))])
        #expect(store.landingApprovals == [Self.id("a")])
        nonisolated(unsafe) var woken = 0
        withObservationTracking { _ = store.landingApprovals } onChange: { woken += 1 }
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("a", "a", held: true), Self.entry("b", "b", .verifying)], request: Self.request("r", "a"))]
        #expect(woken == 0)
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("a", "a"), Self.entry("b", "b", .verifying)])]
        #expect(woken == 1 && store.landingApprovals.isEmpty)
    }

    /// Another session's change never re-runs this one's row.
    @Test func aChangeWakesOnlyTheSessionsItTouched() {
        let store = store([Self.queue([Self.entry("a", "a", .verifying), Self.entry("b", "b")])])
        nonisolated(unsafe) var woken: [String] = []
        for name in ["a", "b"] {
            withObservationTracking { _ = store.queuedLanding(of: Self.id(name)) } onChange: { woken.append(name) }
        }
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("a", "a", .pushing), Self.entry("b", "b")])]
        #expect(woken == ["a"])
    }

    @Test func theSessionThatAskedShowsTheRequestAndANewOneIsAnotherCard() async throws {
        var parent = Fixtures.session("a", in: Self.project), child = Fixtures.session("b", in: Self.project)
        parent.id = Self.id("a")
        child.id = Self.id("b")
        child.parentID = parent.id
        let link = ScriptedLink(welcome: Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [Self.project], sessions: [parent, child], mergeQueues: [
                Self.queue([Self.entry("a", "a", held: true)], request: Self.request("r1", "a")),
            ]), seq: 0))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let first = store.mergeConsent(for: Self.id("a"))
        #expect(first?.projectName == Self.project.name && first?.request.id == "r1")
        #expect(store.mergeConsent(for: Self.id("b")) == nil)
        #expect(store.mergeConsent(in: Self.project.id) == first)
        // One request, answered from any session it holds back.
        store.mergeQueues = [Self.project.id: Self.queue(
            [Self.entry("a", "a", held: true), Self.entry("b", "b", held: true), Self.entry("c", "c")], request: Self.request("r1", "a"))]
        let behind = store.mergeConsent(for: Self.id("b"))
        #expect(behind?.id == first?.id && behind?.isBehindAnother == true)
        #expect(store.queuedChildren(of: parent.id) == [ArchiveChild(sessionID: child.id, name: child.name)] && store.queuedChildren(of: child.id).isEmpty)
        let pending = try #require(behind)
        try await store.answerMergeConsent(pending, .allow(verify: "make"))
        try await store.answerMergeConsent(pending, .decline)
        // The store's own requests after connecting (`deviceList`) may come in between.
        let answers = link.requests.filter { if case .mergeQueueAnswerConsent = $0 { true } else { false } }
        #expect(answers == [
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: Self.project.id, requestID: "r1", allow: true, verify: "make")),
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: Self.project.id, requestID: "r1", allow: false)),
        ])
        #expect(first?.isBehindAnother == false && store.mergeConsent(for: Self.id("c")) == nil)
        if let first { store.mergeConsentDrafts[first.id].verify = "make test" }
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("a", "a", held: true)], request: Self.request("r1", "a"))]
        #expect(first.flatMap { store.mergeConsentDrafts[$0.id].verify } == "make test", "kept while the same is asked")
        store.mergeQueues = [Self.project.id: Self.queue([Self.entry("a", "a", held: true)], request: Self.request("r2", "a"))]
        #expect(store.mergeConsent(for: Self.id("a"))?.id != first?.id)
        #expect(first.flatMap { store.mergeConsentDrafts[$0.id].verify } == nil, "another request starts from its own command")
        store.mergeQueues = [Self.project.id: Self.queue([])]
        #expect(store.mergeConsent(for: Self.id("a")) == nil)
        await store.stop()
    }
}

/// Archiving a session with work in the merge queue (#1592): what `sessionQueued` asks and what each choice sends.
@Suite(.timeLimit(.minutes(1))) struct QueuedArchivePromptTests {
    private static let session = SessionID(host: Fixtures.host, local: "s")
    private static let refusal = ProtocolError(code: .sessionQueued, message: "m")

    private static func landing(_ state: QueuedLanding.State) -> SessionLanding? {
        let entry = QueuedLanding(id: "e", sessionID: session, commit: "c", state: state, submittedAt: .distantPast)
        return SessionLanding(entry, in: ProjectMergeQueue(projectID: Fixtures.project("p").id, entries: [entry]))
    }

    @Test func threeChoicesAndTheRemovalIsAddedToTheRequestSoFar() throws {
        var flow = ArchiveFlow(sessionID: Self.session)
        flow.apply(.keepChildren)
        let prompt = try #require(flow.queuedPrompt(for: Self.refusal, sessionName: "Fix", landing: Self.landing(.waiting)))
        #expect(prompt.title == "“Fix” is in the merge queue")
        #expect(prompt.buttons.map(\.label) == ["Archive When Landed", "Remove from Queue and Archive", "Cancel"])
        #expect(prompt.buttons.map(\.role) == [.plain, .destructive, .cancel] && prompt.message.contains("once its work lands"))
        flow.apply(.removeFromQueue(children: []))
        #expect(flow.params.removeFromQueue == true && flow.params.children == .keep && flow.params.ifIdle == true)
    }

    @Test func aStartedPushOffersNoRemoval() throws {
        let prompt = try #require(ArchiveFlow(sessionID: Self.session).queuedPrompt(for: Self.refusal, sessionName: "Fix", landing: Self.landing(.pushing)))
        #expect(prompt.buttons.map(\.choice) == [.whenLanded, .cancel] && prompt.message.contains("is being pushed"))
    }

    @Test func childrensWorkCanOnlyBeRemoved() throws {
        let child = ArchiveChild(sessionID: SessionID(host: Fixtures.host, local: "c"), name: "Tests")
        let error = ProtocolError(code: .sessionQueued, message: "m", children: [child])
        var flow = ArchiveFlow(sessionID: Self.session)
        let prompt = try #require(flow.queuedPrompt(for: error, sessionName: "Epic", landing: nil))
        #expect(prompt.buttons.map(\.choice) == [.removeAndArchive, .cancel])
        #expect(prompt.message.hasSuffix("Tests"))
        // Refused again: a child's push started, nothing is left to choose.
        flow.apply(.removeFromQueue(children: prompt.children.map(\.sessionID)))
        #expect(flow.queuedPrompt(for: error, sessionName: "Epic", landing: nil) == nil)
    }

    /// The daemon's removal covers the children too: none leaves the queue without having been named.
    @Test func childrenAreNamedBeforeTheirWorkGoesWithTheParents() throws {
        let one = ArchiveChild(sessionID: SessionID(host: Fixtures.host, local: "one"), name: "One")
        let two = ArchiveChild(sessionID: SessionID(host: Fixtures.host, local: "two"), name: "Two")
        var flow = ArchiveFlow(sessionID: Self.session)
        flow.apply(.archiveChildren)
        #expect(flow.request(queuedChildren: [one]) == flow.params, "the daemon asks")
        flow.apply(.removeFromQueue(children: []))
        #expect(flow.params.removeFromQueue == true && flow.request(queuedChildren: [one]).removeFromQueue == nil)
        let prompt = try #require(flow.queuedPrompt(for: Self.refusal, sessionName: "Epic", landing: nil, queuedChildren: [one]))
        #expect(prompt.children == [one] && prompt.buttons.map(\.choice) == [.removeAndArchive, .cancel])
        flow.apply(.removeFromQueue(children: [one.sessionID]))
        #expect(flow.request(queuedChildren: [one]).removeFromQueue == true)
        #expect(flow.queuedPrompt(for: Self.refusal, sessionName: "Epic", landing: nil, queuedChildren: [one, two])?.children == [two], "queued since")
        flow.apply(.keepChildren)
        #expect(flow.request(queuedChildren: [two]).removeFromQueue == true, "kept children keep their work")
    }

    @Test func otherRefusalsAskNothingAboutTheQueue() {
        let flow = ArchiveFlow(sessionID: Self.session)
        #expect(flow.queuedPrompt(for: ProtocolError(code: .workRunning, message: "m"), sessionName: "x", landing: nil) == nil)
        #expect(flow.queuedPrompt(for: ClientError.unexpectedResponse, sessionName: "x", landing: nil) == nil)
    }
}

/// The Merge Queue settings rows (#1592).
@Suite(.timeLimit(.minutes(1))) struct MergeQueueSettingsTests {
    private static func settings(_ entry: ProjectSettingEntry?) -> MergeQueueSettings {
        var project = Fixtures.project("p")
        var settings = ProjectSettings()
        if let entry { settings.entries[.mergeQueueVerify] = entry }
        project.settings = settings
        return MergeQueueSettings(project: project, queue: nil)
    }

    @Test func aFieldWritesTheUsersCommandAndABlankOneRemovesIt() {
        let none = Self.settings(nil)
        #expect(none.verify.isEmpty && none.landed.isEmpty && none.consent == nil)
        #expect(none.commandWrite("make", baseline: "", key: .mergeQueueVerify)?.key == .mergeQueueVerify)
        #expect(none.commandWrite("make", baseline: "make", key: .mergeQueueVerify) == nil)
        #expect(none.commandWrite("", baseline: "make", key: .mergeQueueVerify) == nil, "nothing of the user's to remove")
        let mine = Self.settings(ProjectSettingEntry(user: .string("make"), userApplied: true))
        #expect(mine.verify == "make" && !mine.isWithheld(.mergeQueueVerify))
        #expect(mine.commandWrite(" ", baseline: "make", key: .mergeQueueVerify) == SettingWrite(key: .mergeQueueVerify, user: .remove))
        #expect(mine.commandWrite("make", baseline: "old", key: .mergeQueueVerify) == nil)
    }

    /// #1600: only the branch's Shared command is used; the row says when the folder's is another one.
    @Test func aSharedCommandTheBranchDoesntHaveIsTold() {
        func difference(
            _ entry: ProjectSettingEntry?, branch: MergeQueueCommands?, consented: Bool = true, key: ProjectSettingKey = .mergeQueueVerify
        ) -> MergeQueueSettings.BranchDifference? {
            var project = Fixtures.project("p")
            var settings = ProjectSettings()
            settings.entries[key] = entry
            project.settings = settings
            let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")
            let consent = MergeQueueConsent(destination: main, verify: nil, approvedAt: Date(timeIntervalSince1970: 0))
            let queue = ProjectMergeQueue(projectID: project.id, consent: consented ? consent : nil, shared: branch)
            return MergeQueueSettings(project: project, queue: queue).branchDifference(key)
        }
        let new = ProjectSettingEntry(shared: .string("new\n"))
        #expect(difference(new, branch: MergeQueueCommands(verify: "old")) == .init(branch: "main", value: "old", isPending: true))
        #expect(difference(new, branch: MergeQueueCommands(landed: "old")) == .init(branch: "main", value: nil, isPending: true))
        #expect(difference(nil, branch: MergeQueueCommands(landed: "old"), key: .mergeQueueLanded) == .init(branch: "main", value: "old", isPending: false))
        #expect(difference(new, branch: MergeQueueCommands(verify: "new")) == nil && difference(nil, branch: MergeQueueCommands()) == nil)
        // Not known: an older daemon, nothing approved. The person's own goes before both, once it applies.
        #expect(difference(new, branch: nil) == nil && difference(new, branch: MergeQueueCommands(), consented: false) == nil)
        var mine = new
        mine.user = .string("mine")
        #expect(difference(mine, branch: MergeQueueCommands()) == nil)
        mine.userApplied = false
        #expect(difference(mine, branch: MergeQueueCommands()) != nil)
        #expect(difference(mine, branch: MergeQueueCommands())?.isPending == true)
    }

    /// #1605: the person's own, else the branch's, else on; the project folder's file only while the branch isn't known.
    @Test func theFolderFollowsUnlessTurnedOff() {
        func settings(_ entry: ProjectSettingEntry?, branch: MergeQueueCommands? = nil) -> MergeQueueSettings {
            var project = Fixtures.project("p")
            project.settings = ProjectSettings(entries: entry.map { [.mergeQueueUpdatesFolder: $0] } ?? [:])
            let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")
            let consent = MergeQueueConsent(destination: main, verify: nil, approvedAt: Date(timeIntervalSince1970: 0))
            return MergeQueueSettings(project: project, queue: ProjectMergeQueue(projectID: project.id, consent: consent, shared: branch))
        }
        let sharedOff = ProjectSettingEntry(shared: .bool(false)), mineOff = ProjectSettingEntry(user: .bool(false), userApplied: true)
        var onBranchOff = MergeQueueCommands()
        onBranchOff.updatesProjectFolder = false
        #expect(settings(nil).updatesProjectFolder && !settings(mineOff).updatesProjectFolder && !settings(sharedOff).updatesProjectFolder)
        #expect(settings(sharedOff, branch: MergeQueueCommands()).updatesProjectFolder && !settings(nil, branch: onBranchOff).updatesProjectFolder)
        #expect(!settings(mineOff, branch: MergeQueueCommands()).updatesProjectFolder)
        #expect(settings(sharedOff, branch: MergeQueueCommands()).branchDifference(.mergeQueueUpdatesFolder)
            == .init(branch: "main", value: nil, isPending: true))
        #expect(settings(nil, branch: onBranchOff).branchDifference(.mergeQueueUpdatesFolder) == .init(branch: "main", value: "Off", isPending: false))
        func write(_ change: SettingChange) -> SettingWrite { SettingWrite(key: .mergeQueueUpdatesFolder, user: change) }
        #expect(settings(nil).updatesFolderWrite(false) == write(.set(.bool(false))) && settings(nil).updatesFolderWrite(true) == nil)
        #expect(settings(mineOff).updatesFolderWrite(true) == write(.remove))
        // Off on the branch, which the folder doesn't have yet: the folder's file isn't what is compared with.
        #expect(settings(nil, branch: onBranchOff).updatesFolderWrite(true) == write(.set(.bool(true))))
        let globalOff = settings(ProjectSettingEntry(inherited: .bool(false)), branch: MergeQueueCommands())
        #expect(!globalOff.updatesProjectFolder && globalOff.updatesFolderWrite(true) == write(.set(.bool(true))))
    }

    private static func landing(
        _ entries: [ProjectSettingKey: ProjectSettingEntry], branch: MergeQueueCommands? = nil, consented: Bool = false
    ) -> MergeQueueSettings {
        var project = Fixtures.project("p")
        project.settings = ProjectSettings(entries: entries)
        let consent = MergeQueueConsent(
            destination: MergeQueueDestination(remote: "origin", url: "u", branch: "main"), verify: nil, approvedAt: Date(timeIntervalSince1970: 0))
        return MergeQueueSettings(project: project, queue: ProjectMergeQueue(projectID: project.id, consent: consented ? consent : nil, shared: branch))
    }

    /// #1598: the person's own, the branch's, the global one, an approved queue; else the first landing asks.
    @Test func howWorkLandsComesFromTheFirstThatSaysSo() {
        let own = ProjectSettingEntry(user: .string("none"), userApplied: true, shared: .string("queue"), inherited: .string("pullRequest"))
        let shared = ProjectSettingEntry(shared: .string("queue"), inherited: .string("pullRequest"))
        #expect(Self.landing([:]).method == nil && Self.landing([:], consented: true).method == .queue)
        #expect(Self.landing([.landingMethod: own]).method == .leave && Self.landing([.landingMethod: shared]).method == .queue)
        #expect(Self.landing([.landingMethod: shared], branch: MergeQueueCommands()).method == .pullRequest, "not on the branch yet")
        #expect(Self.landing([.landingMethod: shared], branch: MergeQueueCommands(method: "none")).method == .leave)
        var withheld = own
        withheld.userApplied = false
        #expect(Self.landing([.landingMethod: withheld]).method == .queue && Self.landing([.landingMethod: withheld]).isWithheld(.landingMethod))
        #expect(Self.landing([.landingMethod: shared], branch: MergeQueueCommands(), consented: true).branchDifference(.landingMethod)
            == .init(branch: "main", value: nil, isPending: true))
        #expect(Self.landing([:], branch: MergeQueueCommands(method: "none"), consented: true).branchDifference(.landingMethod)?.value == "Leave It to Me")
    }

    @Test func pickingHowWorkLandsKeepsItAsThePersons() {
        func write(_ change: SettingChange) -> SettingWrite { SettingWrite(key: .landingMethod, user: change) }
        let none = Self.landing([:]), consented = Self.landing([:], consented: true)
        #expect(none.methods == [nil, .queue, .pullRequest, .leave] && consented.methods == [.queue, .pullRequest, .leave])
        #expect(none.methodWrite(.queue) == write(.set(.string("queue"))) && none.methodWrite(nil) == nil && consented.methodWrite(.queue) == nil)
        let own = Self.landing([.landingMethod: ProjectSettingEntry(user: .string("none"), userApplied: true)], branch: MergeQueueCommands(method: "pullRequest"))
        #expect(own.methodWrite(.pullRequest) == write(.remove) && own.methodWrite(.queue) == write(.set(.string("queue"))))
    }

    /// The folder's file may not be on the branch: a pick is kept as the person's, and never hides a global `finished`.
    @Test func whileTheBranchIsntKnownAPickIsAlwaysStored() {
        let moment = ProjectSettingEntry(user: .string("finished"), userApplied: true, shared: .string("asked"), inherited: .string("finished"))
        #expect(Self.landing([.landingWhen: moment]).momentWrite(.asked) == SettingWrite(key: .landingWhen, user: .set(.string("asked"))))
        #expect(Self.landing([.landingWhen: ProjectSettingEntry(shared: .string("asked"), inherited: .string("finished"))]).moment == .finished)
        let method = ProjectSettingEntry(user: .string("none"), userApplied: true, shared: .string("queue"))
        #expect(Self.landing([.landingMethod: method]).methodWrite(.queue) == SettingWrite(key: .landingMethod, user: .set(.string("queue"))))
    }

    /// Moving the shared `finished` to the person's file would turn it on.
    @Test func aSharedLandingChoiceIsntMovedToThePerson() {
        for key in [ProjectSettingKey.landingWhen, .landingMethod] {
            let scope = SettingScope(settings: ProjectSettings(entries: [key: ProjectSettingEntry(shared: .string("finished"))], sharedAvailable: true), key: key)
            #expect(scope.menuActions == [.useShared, .resetToDefault] && scope.write(for: .useUser) == nil)
        }
    }

    @Test func everyChoiceHasItsOwnTitle() {
        #expect(LandingMethod.allCases.map(\.title) == ["Merge Queue", "Pull Request", "Leave It to Me"])
        #expect(LandingMoment.allCases.map(\.title) == ["When I Ask", "When It’s Finished"])
    }

    /// A shared `finished` is a suggestion: picking it stores the person's own.
    @Test func finishedTakesThePersonsWord() {
        func write(_ change: SettingChange) -> SettingWrite { SettingWrite(key: .landingWhen, user: change) }
        let shared = Self.landing([.landingWhen: ProjectSettingEntry(shared: .string("finished"))])
        #expect(shared.moment == .asked && shared.suggestsFinished && shared.momentWrite(.finished) == write(.set(.string("finished"))))
        let on = Self.landing([.landingWhen: ProjectSettingEntry(user: .string("finished"), userApplied: true)], branch: MergeQueueCommands(when: "finished"))
        #expect(on.moment == .finished && !on.suggestsFinished && on.momentWrite(.asked) == write(.remove))
        let declined = Self.landing([.landingWhen: ProjectSettingEntry(user: .string("asked"), userApplied: true, shared: .string("finished"))])
        #expect(declined.moment == .asked && !declined.suggestsFinished)
        let global = ProjectSettingEntry(inherited: .string("finished"))
        #expect(Self.landing([.landingWhen: global]).moment == .finished && Self.landing([.landingWhen: global]).momentWrite(.asked) == write(.set(.string("asked"))))
        #expect(Self.landing([.landingWhen: global], branch: MergeQueueCommands(when: "asked")).moment == .asked)
        #expect(Self.landing([.landingWhen: ProjectSettingEntry(shared: .string("finished"))], branch: MergeQueueCommands(), consented: true)
            .branchDifference(.landingWhen) == nil)
    }

    /// Only the person's own file waits for the trust sheet.
    @Test func onlyThePersonsCommandShowsWithheld() {
        let mine = ProjectSettingEntry(user: .string("mine"), userApplied: false, shared: .string("make check"), sharedApplied: false)
        #expect(Self.settings(mine).isWithheld(.mergeQueueVerify))
        let shared = Self.settings(ProjectSettingEntry(shared: .string("make check"), sharedApplied: false))
        #expect(shared.verify == "make check" && !shared.isWithheld(.mergeQueueVerify))
        #expect(!Self.settings(nil).isWithheld(.mergeQueueVerify))
        var project = Fixtures.project("p")
        project.settings = ProjectSettings(entries: [.mergeQueueVerify: mine], localFileTracked: true)
        let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")
        let queue = ProjectMergeQueue(
            projectID: project.id, consent: MergeQueueConsent(destination: main, verify: nil, approvedAt: Date(timeIntervalSince1970: 0)),
            shared: MergeQueueCommands(verify: "make check"))
        let tracked = MergeQueueSettings(project: project, queue: queue)
        #expect(!tracked.isWithheld(.mergeQueueVerify), "a tracked local file is the repository's")
        #expect(tracked.branchDifference(.mergeQueueVerify) == .init(branch: "main", value: "make check", isPending: true))
    }

    /// The folder's Shared command isn't what runs: typing the same text still makes it the person's.
    @Test func theFoldersCommandCanBeMadeThePersons() {
        let entry = ProjectSettingEntry(user: .string("mine"), shared: .string("make full"), sharedApplied: false)
        #expect(Self.settings(entry).commandWrite("make full", baseline: "mine", key: .mergeQueueVerify)
            == SettingWrite(key: .mergeQueueVerify, user: .set(.string("make full"))))
        let scope = SettingScope(settings: ProjectSettings(entries: [.mergeQueueVerify: entry], sharedAvailable: true), key: .mergeQueueVerify)
        #expect(!scope.sharedNeedsTrust && scope.kind == .override)
    }
}

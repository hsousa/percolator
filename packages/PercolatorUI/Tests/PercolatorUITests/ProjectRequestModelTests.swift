import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1732 (ADR 0078): the card of a project an agent asks for: its suggestions, what the person changes, and the answer.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ProjectRequestModelTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let main = SidebarSpace(id: SpaceID(host: host, local: "main"), name: "Main", color: .blue)
    static let work = SidebarSpace(id: SpaceID(host: host, local: "work"), name: "Work", color: .blue)

    static func pending(
        _ kind: ProjectRequest.Kind, name: String? = nil, path: String? = nil, parent: String? = nil, state: ProjectRequest.State = .pending,
        cloneID: String? = nil, failure: ProjectCloneFailure? = nil
    ) -> PendingProjectRequest {
        PendingProjectRequest(sessionID: session, sessionName: "fix it", request: ProjectRequest(
            id: "r", kind: kind, path: kind == .folder ? path ?? "/code/app" : nil, url: kind == .clone ? "https://github.com/acme/widgets" : nil,
            name: kind == .create ? name ?? "moon" : name, parent: parent, reason: "The fix belongs there.",
            requestedAt: Date(timeIntervalSince1970: 0), state: state, cloneID: cloneID, failure: failure))
    }

    @MainActor final class Host {
        var answers: [ProjectRequestAnswerParams] = []
        var failure: (any Error)?
        var clones: [ProjectClone] = []
        var cancelled: [String] = []
        var state = HostDestination.State.newFolder
        var checks: [String] = []
        /// Holds an answer until it is let go.
        var gate: AsyncStream<Void>?

        private func checked(_ path: String) -> HostDestination.State {
            checks.append(path)
            return state
        }

        func model(_ pending: PendingProjectRequest, isLocal: Bool = true, armed: Bool = true) async -> ProjectRequestModel {
            let spaces = [main, work]
            let placement = ProjectPlacement(
                spaces: { spaces }, suggested: { main.id }, suggestedLocation: pending.request.parent,
                defaultFolder: { HostDirectory(path: $0 == work.id ? "/work" : "/code", home: "/Users/me", parent: nil, entries: [], places: [], projectFolders: []) })
            let model = ProjectRequestModel(
                pending: pending, hostName: "Studio", isLocal: isLocal, placement: placement,
                source: ProjectRequestModel.Source(
                    answer: { [self] in
                        answers.append($0)
                        if let gate { for await _ in gate { break } }
                        if let failure { throw failure }
                    },
                    clones: { [self] in clones }, cancelClone: { [self] in cancelled.append($0) },
                    browse: { HostDirectory(path: $0 ?? "/code", home: "/Users/me", parent: nil, entries: [], places: [], projectFolders: []) },
                    check: { [self] parent, name, _ in
                        let state = await checked("\(parent)/\(name ?? "")")
                        return HostDestination(path: "\(parent)/\(name ?? "")", parent: parent, home: "/Users/me", state: state)
                    }),
                clock: ImmediateClock())
            await model.start()
            if armed { model.arm() }
            return model
        }
    }

    // MARK: What it says

    @Test func theCardSaysWhatAndMarksTheReasonAsTheAgents() async {
        let host = Host()
        let folder = await host.model(Self.pending(.folder))
        #expect(folder.title == "Add a folder as a project?" && folder.folder == "/code/app" && folder.repository == nil)
        #expect(!folder.showsName && !folder.makesFolder)
        #expect(folder.reason == "As described by the agent: The fix belongs there.")
        #expect(folder.eyebrow == "New project · from “fix it”")
        #expect(await host.model(Self.pending(.folder, name: "App"), isLocal: false).eyebrow.contains("on Studio"))

        let clone = await host.model(Self.pending(.clone))
        #expect(clone.title == "Clone and add a project?")
        #expect(clone.repository?.title == "acme/widgets" && clone.repository?.url == "https://github.com/acme/widgets")

        let new = await host.model(Self.pending(.create))
        #expect(new.title == "Create a project?" && new.showsName && new.name == "moon" && new.isNew)
    }

    // MARK: Allow

    @Test func allowSendsWhatTheCardShows() async {
        let host = Host()
        let folder = await host.model(Self.pending(.folder))
        await folder.answer(.allow)
        #expect(host.answers == [ProjectRequestAnswerParams(
            sessionID: Self.session, requestID: "r", answer: .allow, path: "/code/app", space: Self.main.id)])

        host.answers = []
        let clone = await host.model(Self.pending(.clone, name: "Widgets", parent: "/suggested"))
        #expect(await waitFor { clone.canAllow })
        await clone.answer(.allow)
        #expect(host.answers == [ProjectRequestAnswerParams(
            sessionID: Self.session, requestID: "r", answer: .allow, name: "Widgets", space: Self.main.id, parent: "/suggested")])
    }

    @Test func editedValuesAreWhatIsAllowed() async {
        let host = Host()
        let model = await host.model(Self.pending(.create))
        #expect(model.placement.location == "/code")
        model.name = "  sun  "
        model.usesGit = false
        await model.placement.choose(space: Self.work.id)
        #expect(model.placement.location == "/work", "the location follows the space until it is chosen")
        model.destination.update(name: "sun")
        #expect(await waitFor { model.canAllow })
        #expect(host.checks.last == "/work/sun")
        await model.answer(.allow)
        #expect(host.answers == [ProjectRequestAnswerParams(
            sessionID: Self.session, requestID: "r", answer: .allow, name: "sun", space: Self.work.id, parent: "/work", git: false)])
    }

    /// The picker comes back with a location, which then stays whatever the space; it allows nothing.
    @Test func thePickerSetsTheLocationAndAllowsNothing() async {
        let host = Host()
        let model = await host.model(Self.pending(.clone))
        let picker = model.makePicker()
        picker.onChosen?("/elsewhere")
        #expect(model.placement.location == "/elsewhere" && host.answers.isEmpty)
        await model.placement.choose(space: Self.work.id)
        #expect(model.placement.location == "/elsewhere")
        #expect(await waitFor { model.canAllow })
        await model.answer(.allow)
        #expect(host.answers.first?.parent == "/elsewhere" && host.answers.first?.space == Self.work.id)
    }

    @Test func allowNeedsANameAndAPlaceButDenyDoesNot() async {
        let host = Host()
        host.state = .notEmpty
        let taken = await host.model(Self.pending(.clone))
        #expect(await waitFor { taken.destination.answer != nil })
        #expect(!taken.canAllow && taken.canDeny)
        await taken.answer(.allow)
        #expect(host.answers.isEmpty)
        await taken.answer(.deny)
        #expect(host.answers == [ProjectRequestAnswerParams(sessionID: Self.session, requestID: "r", answer: .deny)])

        host.state = .newFolder
        let unnamed = await host.model(Self.pending(.create))
        unnamed.name = "  "
        #expect(!unnamed.canAllow && unnamed.canDeny)
    }

    // MARK: Arming

    @Test func nothingIsSentBeforeTheCardIsArmedAndAnotherFolderArmsItAgain() async {
        let host = Host()
        let model = await host.model(Self.pending(.folder), armed: false)
        #expect(!model.canAllow && !model.canDeny)
        await model.answer(.allow)
        #expect(host.answers.isEmpty)
        model.arm()
        #expect(model.canAllow)
        let key = model.armKey
        model.update(Self.pending(.folder, path: "/code/other"))
        #expect(!model.canAllow && model.armKey != key && model.folder == "/code/other")
    }

    // MARK: Being added, and failing

    @Test func whileAnAnswerIsUnderWayNothingElseIsSent() async {
        let host = Host()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        host.gate = gate
        let model = await host.model(Self.pending(.folder))
        let answering = Task { await model.answer(.allow) }
        #expect(await waitFor { model.isWorking })
        #expect(model.isAdding && !model.canDeny && !model.canAllow && model.progress == "Adding the project…")
        await model.answer(.deny)
        open.yield()
        await answering.value
        #expect(host.answers.count == 1 && !model.isAdding)
    }

    @Test func aRunningCloneShowsHowFarItIsAndCanBeCancelled() async {
        let host = Host()
        let model = await host.model(Self.pending(.clone, state: .working, cloneID: "c"))
        #expect(model.isAdding && model.clone == nil && !model.canCancel, "the clone's own state isn't here yet")
        host.clones = [ProjectClone(id: "c", url: "https://github.com/acme/widgets", path: "/code/widgets", phase: .receiving, percent: 40)]
        #expect(model.canCancel && model.progress == CloneText.progress(host.clones[0]))
        await model.cancelClone()
        #expect(host.cancelled == ["c"])
        host.clones[0].phase = .adding
        #expect(!model.canCancel)
    }

    /// A failure is about the location it was for; another one clears it, going back shows it.
    @Test func aFailedCloneIsToldForItsLocationOnly() async {
        let host = Host()
        let model = await host.model(Self.pending(.clone, parent: "/code", state: .working, cloneID: "c"))
        #expect(model.problem == nil)
        model.update(Self.pending(.clone, parent: "/code", failure: ProjectCloneFailure(kind: .signIn, message: "denied")))
        #expect(model.problem?.title == "Couldn’t clone acme/widgets")
        #expect(model.problem?.commands == ["gh auth login", "gh auth setup-git"])
        #expect(await waitFor { model.canAllow })
        model.makePicker().onChosen?("/elsewhere")
        #expect(model.problem == nil)
        model.makePicker().onChosen?("/code")
        #expect(model.problem != nil)
    }

    /// Allowed on another device and failed there: this card takes over where it was for, and says why.
    @Test func whatAnotherDeviceAllowedIsTakenOver() async {
        let host = Host()
        func failed() -> PendingProjectRequest {
            var pending = Self.pending(.clone, name: "Theirs", parent: "/work", failure: ProjectCloneFailure(kind: .signIn, message: "denied"))
            pending.request.space = Self.work.id
            return pending
        }
        let model = await host.model(Self.pending(.clone))
        #expect(model.placement.location == "/code" && model.placement.space == Self.main.id)
        model.update(failed())
        #expect(model.placement.location == "/work" && model.placement.space == Self.work.id && model.name == "Theirs")
        #expect(model.problem?.title == "Couldn’t clone acme/widgets")
        // What the person chose here stays.
        let chosen = await host.model(Self.pending(.clone, name: "Mine"))
        chosen.name = "Ours"
        chosen.makePicker().onChosen?("/elsewhere")
        chosen.update(failed())
        #expect(chosen.placement.location == "/elsewhere" && chosen.name == "Ours" && chosen.problem == nil)
    }

    @Test func aRefusedAllowSaysWhyUntilAValueChanges() async {
        let host = Host()
        host.failure = ProtocolError(code: .invalidRequest, message: "No such folder.")
        let model = await host.model(Self.pending(.create))
        #expect(await waitFor { model.canAllow })
        await model.answer(.allow)
        #expect(model.problem != nil && !model.isAdding)
        model.usesGit = false
        #expect(model.problem == nil)
    }

    @Test func aRequestThatIsGoneIsNoProblemAndOneRefusedAsNotThePersonIs() async {
        let host = Host()
        host.failure = ProtocolError(code: .notFound, message: "gone")
        let model = await host.model(Self.pending(.folder))
        await model.answer(.allow)
        #expect(model.problem == nil)
        host.failure = ProtocolError(code: .personRequired, message: "no")
        await model.answer(.allow)
        #expect(model.notThePerson && model.problem != nil && !model.canAllow && !model.canDeny)
    }

    // MARK: On the surface

    /// What the person typed on a card outlives a look at another chat; a request that is gone takes its card along.
    @Test func theSurfaceKeepsOneCardPerRequest() async {
        let host = Host()
        let pending = Self.pending(.create)
        let made = await host.model(pending)
        var count = 0
        let all = AgentProjectRequests(pending: [pending], makeModel: { _ in count += 1; return made })
        let state = AgentSurfaceState()
        let first = state.projectRequest(pending, in: all)
        #expect(first === made && state.projectRequest(pending, in: all) === made && count == 1)
        var other = pending
        other.request.id = "r2"
        _ = state.projectRequest(other, in: AgentProjectRequests(pending: [other], makeModel: { _ in count += 1; return made }))
        _ = state.projectRequest(pending, in: all)
        #expect(count == 3)
        #expect(AgentProjectRequests(pending: [pending]).pending.isEmpty, "no card without a way to answer it")
    }

    /// From a daemon's store: the session's own requests, in the asking project's space until the agent or the person says another.
    @Test func aStoresRequestsBecomeCards() async throws {
        var asking = SpaceFixtures.session("s", in: SpaceFixtures.c), other = SpaceFixtures.session("t", in: SpaceFixtures.a)
        func request(_ id: String, space: SpaceID?) -> ProjectRequest {
            ProjectRequest(id: id, kind: .create, name: id, space: space, parent: "/suggested", reason: "r", requestedAt: Date(timeIntervalSince1970: 0))
        }
        asking.projectRequests = [request("gone", space: SpaceID(host: SpaceFixtures.host, local: "deleted")), request("play", space: SpaceFixtures.play)]
        other.projectRequests = [request("theirs", space: nil)]
        let (store, _) = await SpaceFixtures.connected(sessions: [asking, other])
        let requests = AgentProjectRequests(store: store, sessionID: asking.id, hostName: "Studio", isLocal: true, openPrivacySettings: {})
        #expect(requests.pending.map(\.id) == ["gone", "play"] && requests.openPrivacySettings != nil)
        #expect(AgentProjectRequests(store: store, sessionID: asking.id, hostName: "Studio", isLocal: false, openPrivacySettings: {}).openPrivacySettings == nil)
        let models = requests.pending.compactMap { requests.makeModel?($0) }
        #expect(models.map(\.placement.space) == [SpaceFixtures.work, SpaceFixtures.play])
        let model = try #require(models.last)
        await model.start()
        #expect(model.placement.location == "/suggested")
        model.arm()
        await model.answer(.deny)
        #expect(model.problem == nil)
        await store.stop()
    }

    private struct ImmediateClock: Clock {
        let base = ContinuousClock()
        var now: ContinuousClock.Instant { base.now }
        var minimumResolution: Duration { .zero }
        func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws { try Task.checkCancellation() }
    }
}

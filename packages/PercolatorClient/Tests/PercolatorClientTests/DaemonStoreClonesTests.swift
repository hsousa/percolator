import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Clones into projects in the store (#1726): the host's list, the requests, and being told how one ended.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreClonesTests {
    private nonisolated static func clone(_ phase: ProjectClone.Phase = .connecting, id: String = "1", failure: ProjectCloneFailure? = nil) -> ProjectClone {
        ProjectClone(id: id, url: "https://github.com/acme/widgets", path: "/h/Code/widgets", phase: phase, failure: failure)
    }

    private nonisolated static func welcome(_ clones: [ProjectClone] = []) -> Welcome {
        var welcome = Fixtures.welcome()
        welcome.snapshot.projectClones = clones
        return welcome
    }

    private func connected(_ links: [ScriptedLink], gate: SleepGate = SleepGate(), cleans: Bool = false) async -> DaemonStore {
        let connector = ScriptedConnector()
        for link in links { connector.enqueue(link) }
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, cleansNames: cleans)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theWelcomeAndTheEventAreTheList() async {
        let link = ScriptedLink(welcome: Self.welcome([Self.clone()]))
        let store = await connected([link])
        #expect(store.projectClones == [Self.clone()])
        link.emit(1, .projectClones(ProjectClones(clones: [Self.clone(.receiving)])))
        await waitUntil { store.projectClones == [Self.clone(.receiving)] }
        link.emit(2, .projectClones(ProjectClones(clones: [])))
        await waitUntil { store.projectClones.isEmpty }
        await store.stop()
    }

    @Test func cloningAndCancellingAreAsked() async throws {
        let space = SpaceID(host: Fixtures.host, local: "side")
        let link = ScriptedLink(welcome: Self.welcome()) { request in
            if case .projectClone = request { .projectClone(Self.clone()) } else { .accepted }
        }
        let store = await connected([link])
        let started = try await store.cloneProject(url: "acme/widgets", parent: "/h/Code", space: space)
        #expect(started == Self.clone())
        #expect(store.projectClones == [Self.clone()], "the answer came before the list that has it")
        try await store.cancelClone("1")
        #expect(link.requests.filter { $0.method.hasPrefix("project.") } == [
            .projectClone(ProjectCloneParams(url: "acme/widgets", parent: "/h/Code", space: space)), .projectCancelClone(ProjectCloneTarget(id: "1")),
        ])
        await store.stop()
    }

    @Test func anAnswerOfAnotherKindIsAnError() async {
        let store = await connected([ScriptedLink(welcome: Self.welcome()) { _ in .project(Fixtures.project()) }])
        await #expect(throws: ClientError.self) { try await store.cloneProject(url: "a/b", parent: "/h") }
        await #expect(throws: ClientError.self) { try await store.cancelClone("1") }
        #expect(store.projectClones.isEmpty)
        await store.stop()
    }

    /// The list got further than the answer: it stays.
    @Test func aLateAnswerNeverTakesTheListBack() async throws {
        let link = ScriptedLink(welcome: Self.welcome([Self.clone(.receiving)])) { _ in .projectClone(Self.clone()) }
        let store = await connected([link])
        _ = try await store.cloneProject(url: "acme/widgets", parent: "/h/Code")
        #expect(store.projectClones == [Self.clone(.receiving)])
        await store.stop()
    }

    @Test func whoFollowsIsToldOnceHowItEnded() async {
        let link = ScriptedLink(welcome: Self.welcome([Self.clone(), Self.clone(id: "2")]))
        let store = await connected([link])
        var ends: [ProjectClone?] = []
        store.followClone("1") { ends.append($0) }
        #expect(ends.isEmpty)
        let failed = Self.clone(.failed, failure: ProjectCloneFailure(kind: .network))
        link.emit(1, .projectClones(ProjectClones(clones: [failed, Self.clone(.receiving, id: "2")])))
        await waitUntil { ends == [failed] }
        link.emit(2, .projectClones(ProjectClones(clones: [Self.clone(.resolving, id: "2")])))
        await waitUntil { store.projectClones.count == 1 }
        #expect(ends == [failed])
        // Cancelled: the host no longer knows it.
        store.followClone("2") { ends.append($0) }
        link.emit(3, .projectClones(ProjectClones(clones: [])))
        await waitUntil { ends == [failed, nil] }
        await store.stop()
    }

    @Test func oneThatAlreadyEndedIsToldAtOnce() async {
        let store = await connected([ScriptedLink(welcome: Self.welcome([Self.clone(.finished)]))])
        var ends: [ProjectClone?] = []
        store.followClone("1") { ends.append($0) }
        #expect(ends == [Self.clone(.finished)])
        await store.stop()
    }

    /// It ended while the link was down: the next welcome says so.
    @Test func followingSurvivesALostConnection() async {
        let first = ScriptedLink(welcome: Self.welcome([Self.clone()])), second = ScriptedLink(welcome: Self.welcome([Self.clone(.finished)]))
        let gate = SleepGate()
        let store = await connected([first, second], gate: gate)
        var ends: [ProjectClone?] = []
        store.followClone("1") { ends.append($0) }
        first.drop()
        await waitUntil { gate.release(); return ends == [Self.clone(.finished)] }
        await store.stop()
    }

    /// The daemon crashed: nobody cancelled it, so whoever waits is told.
    @Test(arguments: [true, false]) func aCloneLostWithItsDaemonFails(restarted: Bool) async {
        var before = Self.welcome([Self.clone(.receiving)]), after = Self.welcome()
        (before.epoch, after.epoch) = ("one", restarted ? "two" : "one")
        let first = ScriptedLink(welcome: before), gate = SleepGate()
        let store = await connected([first, ScriptedLink(welcome: after)], gate: gate)
        var ends: [ProjectClone?] = []
        store.followClone("1") { ends.append($0) }
        first.drop()
        await waitUntil { gate.release(); return !ends.isEmpty }
        // The same daemon, without it: cancelled by another client meanwhile.
        #expect(ends == [restarted ? Self.clone(.failed, failure: ProjectCloneFailure(kind: .interrupted, leftFiles: true)) : nil])
        #expect(store.projectClones.isEmpty)
        await store.stop()
    }

    @Test func anOlderDaemonCantClone() async {
        for (version, can) in [(274, false), (ProtocolVersion.current, true)] {
            var welcome = Self.welcome()
            welcome.protocolVersion = version
            let store = await connected([ScriptedLink(welcome: welcome)])
            #expect(store.supportsClone == can)
            await store.stop()
        }
    }

    /// A remote's text is shown while it clones and in the failure: no control or bidi characters.
    @Test func aRemotesTextIsCleaned() async throws {
        let hostile = ProjectClone(
            id: "1", url: "https://a.test/x\u{202E}y", path: "/h/\u{202E}x", phase: .failed, failure: ProjectCloneFailure(kind: .other, message: "no\u{202E}pe"))
        let link = ScriptedLink(welcome: Self.welcome([hostile])) { _ in .projectClone(hostile) }
        let store = await connected([link], cleans: true)
        let clone = try #require(store.projectClones.first)
        #expect(clone.url == "https://a.test/xy" && clone.path == "/h/x" && clone.failure?.message == "nope")
        link.emit(1, .projectClones(ProjectClones(clones: [hostile, Self.clone(id: "2")])))
        await waitUntil { store.projectClones.count == 2 }
        #expect(store.projectClones.first == clone)
        #expect(try await store.cloneProject(url: "u", parent: "/h") == clone)
        await store.stop()
    }
}

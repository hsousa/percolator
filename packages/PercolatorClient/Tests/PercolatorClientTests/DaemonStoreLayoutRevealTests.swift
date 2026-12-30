import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `layout.revealed` (#67) reaches every `layoutReveals()` stream; it is one-shot: nothing is kept or replayed.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreLayoutRevealTests {
    private func connected(_ welcome: Welcome) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: { _ in .accepted })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRevealReachesEveryStream() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        var first = store.layoutReveals().makeAsyncIterator()
        var second = store.layoutReveals().makeAsyncIterator()
        #expect(store.layoutRevealStreamCount == 2)
        let reveal = LayoutRevealParams(sessionID: session.id, surface: .diff)
        link.emit(1, .layoutRevealed(reveal))
        #expect(await first.next() == reveal)
        #expect(await second.next() == reveal)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRevealIsNotKeptForLaterStreams() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        let sessionsBefore = store.sessions
        var early = store.layoutReveals().makeAsyncIterator()
        let first = LayoutRevealParams(sessionID: session.id, surface: .diff)
        link.emit(1, .layoutRevealed(first))
        #expect(await early.next() == first)
        // A stream made after the reveal sees only later ones; the mirror is unchanged.
        var late = store.layoutReveals().makeAsyncIterator()
        let second = LayoutRevealParams(sessionID: session.id, surface: .files)
        link.emit(2, .layoutRevealed(second))
        #expect(await late.next() == second)
        #expect(await early.next() == second)
        #expect(store.sessions == sessionsBefore)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEndedStreamIsDropped() async throws {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [Fixtures.session("main", in: project)]))
        let task = Task { for await _ in store.layoutReveals() {} }
        #expect(await waitFor { store.layoutRevealStreamCount == 1 })
        task.cancel()
        await task.value
        #expect(await waitFor { store.layoutRevealStreamCount == 0 })
        await store.stop()
    }

    /// #1695: the tab a panel click opened can be in the answer before it is in the mirror, or closed already.
    @Test func aTabIsWaitedForUntilItArrivesOrTheLimit() async throws {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        session.layout = SessionLayout(main: [])
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        let clock = ManualClock()
        let late = Task { await store.tabArrives(.files, in: session.id, within: .seconds(5), clock: clock) }
        await clock.waitForSleepers(1)
        session.layout = SessionLayout(main: [.files])
        link.emit(1, .sessionUpserted(session))
        #expect(await late.value)
        #expect(await store.tabArrives(.files, in: session.id, clock: clock), "open already")

        let gone = Task { await store.tabArrives(.diff, in: session.id, within: .seconds(5), clock: clock) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await !gone.value)
        await store.stop()
    }
}

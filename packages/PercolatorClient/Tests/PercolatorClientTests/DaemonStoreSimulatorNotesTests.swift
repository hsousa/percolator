import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Notes on simulators through the store (#1648), as `DaemonStoreBrowserNotesTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSimulatorNotesTests {
    nonisolated private static let tab = SimulatorTabID(host: Fixtures.host, local: "m")
    nonisolated private static let note = PromptNote(id: "n", text: "t", target: .control(.spot(x: 0, y: 0)))
    nonisolated private static let tree = SimulatorUITree(width: 1, height: 2, elements: [], app: "Shop")

    private func connected(
        version: Int = ProtocolVersion.current, _ responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink, SessionID) {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        var welcome = Fixtures.welcome(projects: [project], sessions: [session])
        welcome.protocolVersion = version
        let link = ScriptedLink(welcome: welcome, responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link, session.id)
    }

    @Test func eventsReachTheirTabsStreamsAndAnEndedOneIsDropped() async {
        let (store, link, session) = await connected()
        do {
            var mine = store.simulatorNotesEvents(for: Self.tab).makeAsyncIterator()
            link.emit(1, .simulatorNotes(SimulatorNotes(sessionID: session, tabID: SimulatorTabID(host: Fixtures.host, local: "x"), notes: [])))
            link.emit(2, .simulatorNotes(SimulatorNotes(sessionID: session, tabID: Self.tab, notes: [Self.note])))
            #expect(await mine.next()?.notes == [Self.note])
        }
        #expect(await waitFor { store.simulatorNotesStreams.count == 0 })
        await store.stop()
    }

    @Test func requestsAnswerWhatTheDaemonSaid() async throws {
        let (store, link, session) = await connected { request in
            switch request {
            case .simulatorNotesList(let target): .simulatorNotes(SimulatorNotes(sessionID: target.sessionID, tabID: target.tabID, notes: [Self.note]))
            case .simulatorNotesAdd: .simulatorNote(Self.note)
            case .simulatorUITree: .simulatorUITree(Self.tree)
            default: .accepted
            }
        }
        let add = SimulatorNoteAddParams(sessionID: session, tabID: Self.tab, udid: "U", x: 0, y: 0, text: "")
        let changes: [Request] = [
            .simulatorNotesEdit(SimulatorNoteEditParams(sessionID: session, tabID: Self.tab, id: "n", text: "x")),
            .simulatorNotesRemove(SimulatorNoteTarget(sessionID: session, tabID: Self.tab, id: "n")),
            .simulatorNotesSetAgent(SimulatorNoteAgentParams(sessionID: session, tabID: Self.tab, agentID: nil)),
            .simulatorNotesSend(SimulatorNoteSendParams(sessionID: session, tabID: Self.tab)),
        ]
        #expect(store.supportsSimulatorNotes)
        #expect(try await store.simulatorNotes(of: SimulatorNotesTarget(sessionID: session, tabID: Self.tab)).notes == [Self.note])
        #expect(try await store.addSimulatorNote(add) == Self.note)
        #expect(try await store.simulatorUITree(SimulatorDeviceParams(sessionID: session, udid: "U")) == Self.tree)
        for change in changes {
            switch change {
            case .simulatorNotesEdit(let params): try await store.editSimulatorNote(params)
            case .simulatorNotesRemove(let target): try await store.removeSimulatorNote(target)
            case .simulatorNotesSetAgent(let params): try await store.setSimulatorNotesAgent(params)
            case .simulatorNotesSend(let params): try await store.sendSimulatorNotes(params)
            default: break
            }
            #expect(link.intents.contains(change), "\(change.method)")
        }
        await store.stop()
    }

    @Test func aWrongAnswerThrows() async {
        let (store, _, session) = await connected { request in if case .simulatorNotesSend = request { .simulatorNote(Self.note) } else { .accepted } }
        let target = SimulatorNotesTarget(sessionID: session, tabID: Self.tab)
        await #expect(throws: ClientError.self) { try await store.simulatorNotes(of: target) }
        await #expect(throws: ClientError.self) { try await store.simulatorUITree(SimulatorDeviceParams(sessionID: session, udid: "U")) }
        await #expect(throws: ClientError.self) {
            try await store.addSimulatorNote(SimulatorNoteAddParams(sessionID: session, tabID: Self.tab, udid: "U", x: 0, y: 0, text: ""))
        }
        await #expect(throws: ClientError.self) { try await store.sendSimulatorNotes(SimulatorNoteSendParams(sessionID: session, tabID: Self.tab)) }
        await store.stop()
    }

    @Test func anOlderHostHasNone() async {
        let (store, _, _) = await connected(version: ProtocolVersion.simulatorNotes - 1)
        #expect(!store.supportsSimulatorNotes && store.supportsBrowserNotes)
        await store.stop()
    }
}

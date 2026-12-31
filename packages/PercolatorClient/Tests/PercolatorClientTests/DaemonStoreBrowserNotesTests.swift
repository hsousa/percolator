import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Page notes through the store (#1646): plain requests, and `browser.notes` to its tab's streams only.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserNotesTests {
    nonisolated private static let tab = BrowserTabID(host: Fixtures.host, local: "b")
    nonisolated private static let element = PageElement(selector: ["#a"], tag: "a", x: 0, y: 0, width: 1, height: 1)
    nonisolated private static let note = PromptNote(id: "n", text: "t", target: .element(element))

    private func connected(_ responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink, Session) {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        session.browserTabs = [BrowserTab(id: Self.tab, url: "https://a.test/")]
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link, session)
    }

    @Test func eventsReachTheirTabsStreamsOnlyAndTheNewestWaits() async {
        let (store, link, session) = await connected()
        let other = BrowserTabID(host: Fixtures.host, local: "c")
        var mine = store.browserNotesEvents(for: Self.tab).makeAsyncIterator()
        var theirs = store.browserNotesEvents(for: other).makeAsyncIterator()
        link.emit(1, .browserNotes(BrowserNotes(sessionID: session.id, tabID: Self.tab, notes: [])))
        link.emit(2, .browserNotes(BrowserNotes(sessionID: session.id, tabID: Self.tab, notes: [Self.note])))
        link.emit(3, .browserNotes(BrowserNotes(sessionID: session.id, tabID: other, notes: [])))
        #expect(await theirs.next()?.tabID == other)
        #expect(await mine.next()?.notes == [Self.note])
        await store.stop()
    }

    /// #1682: a click that follows its move at once isn't lost.
    @Test func anAgentsPointersAllReachTheirTab() async throws {
        let (store, link, session) = await connected()
        var pointers = store.browserAgentPointers(for: Self.tab).makeAsyncIterator()
        let sent = try [BrowserAgentPointer.Kind.move, .click].map { try #require(BrowserAgentPointer(kind: $0, x: 0.5, y: 0.5)) }
        let other = BrowserTabID(host: Fixtures.host, local: "c")
        link.emit(1, .browserAgentPointer(BrowserAgentPointerEvent(sessionID: session.id, tabID: other, pointer: sent[1])))
        for (index, pointer) in sent.enumerated() {
            link.emit(UInt64(index + 2), .browserAgentPointer(BrowserAgentPointerEvent(sessionID: session.id, tabID: Self.tab, pointer: pointer)))
        }
        #expect(await pointers.next() == sent[0])
        #expect(await pointers.next() == sent[1])
        await store.stop()
    }

    /// #1707.
    @Test func aClickInAnIssuePageReachesItsTab() async throws {
        let (store, link, session) = await connected()
        var clicks = store.browserSectionActions(for: Self.tab).makeAsyncIterator()
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        let other = BrowserSectionAction(sessionID: session.id, tabID: BrowserTabID(host: Fixtures.host, local: "c"), item: item)
        let mine = BrowserSectionAction(sessionID: session.id, tabID: Self.tab, item: item)
        link.emit(1, .browserSectionAction(other))
        link.emit(2, .browserSectionAction(mine))
        #expect(await clicks.next() == mine)
        await store.stop()
    }

    @Test func anEndedStreamIsDropped() async {
        let (store, _, _) = await connected()
        let task = Task { for await _ in store.browserNotesEvents(for: Self.tab) {} }
        #expect(await waitFor { store.browserNotesStreams.count == 1 })
        task.cancel()
        await task.value
        #expect(await waitFor { store.browserNotesStreams.count == 0 })
        await store.stop()
    }

    @Test func requestsAnswerWhatTheDaemonSaid() async throws {
        let session = Fixtures.session("main", in: Fixtures.project()).id
        let (store, link, _) = await connected { request in
            switch request {
            case .browserNotesList: .browserNotes(BrowserNotes(sessionID: session, tabID: Self.tab, notes: [Self.note]))
            case .browserNotesLookup: .browserNoteFound(BrowserNoteFound(view: nil, element: Self.element))
            case .browserNotesAdd: .browserNote(Self.note)
            default: .accepted
            }
        }
        let query = PageElementQuery(x: 0.5, y: 0.5)
        #expect(store.supportsBrowserNotes)
        #expect(try await store.browserNotes(of: Self.tab).notes == [Self.note])
        #expect(try await store.lookUpPageElement(BrowserNoteLookupParams(tabID: Self.tab, query: query)).element == Self.element)
        #expect(try await store.addBrowserNote(BrowserNoteAddParams(tabID: Self.tab, query: query, text: "")) == Self.note)
        try await store.editBrowserNote(BrowserNoteEditParams(tabID: Self.tab, id: "n", text: "x"))
        try await store.removeBrowserNote(BrowserNoteTarget(tabID: Self.tab, id: "n"))
        try await store.setBrowserNotesAgent(BrowserNoteAgentParams(tabID: Self.tab, agentID: nil))
        try await store.sendBrowserNotes(BrowserNoteSendParams(tabID: Self.tab))
        let last = link.intents
        #expect(last.contains(.browserNotesEdit(BrowserNoteEditParams(tabID: Self.tab, id: "n", text: "x"))))
        #expect(last.contains(.browserNotesSend(BrowserNoteSendParams(tabID: Self.tab))))
        await store.stop()
    }

    @Test func aWrongAnswerThrows() async {
        let (store, _, _) = await connected()
        let query = PageElementQuery(x: 0.5, y: 0.5)
        await #expect(throws: ClientError.self) { try await store.browserNotes(of: Self.tab) }
        await #expect(throws: ClientError.self) { try await store.lookUpPageElement(BrowserNoteLookupParams(tabID: Self.tab, query: query)) }
        await #expect(throws: ClientError.self) { try await store.addBrowserNote(BrowserNoteAddParams(tabID: Self.tab, query: query, text: "")) }
        await store.stop()
    }
}

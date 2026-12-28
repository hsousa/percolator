import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// Notes on the pages of browser tabs (#1644).
struct BrowserNotedTabs: NotedTabs {
    let store: StateStore
    let browser: BrowserService

    static var kind: String { "browser" }
    static var pictureName: String { "page" }
    static func noSuchTab(_ id: BrowserTabID) -> ProtocolError { BrowserService.noSuchTab(id) }
    static func prompt(_ sent: PromptNotes) -> String { PageNotesPrompt.text(sent) }
    static func event(_ notes: [PromptNote], of id: BrowserTabID, in session: SessionID) -> Event {
        .browserNotes(BrowserNotes(sessionID: session, tabID: id, notes: notes))
    }

    func holder(of id: BrowserTabID) async -> Session? { await store.session(containingBrowserTab: id) }
    func live(_ id: BrowserTabID) async throws -> (session: Session, tab: BrowserTab) { try await browser.liveTab(id) }
    func capture(_ query: PageElementQuery, in id: BrowserTabID) async throws -> NotedTarget {
        let noted = try await browser.noteElement(query, in: id)
        return NotedTarget(target: .element(noted.element), view: noted.view, picture: noted.picture.data, pictureType: noted.picture.type)
    }
    func setAgent(_ agent: AgentID?, of id: BrowserTabID) async throws { try await store.setBrowserNotesAgent(agent, of: id) }
    func setCount(_ count: Int, of id: BrowserTabID) async -> Bool { await store.setBrowserNoteCount(count, of: id) }
    func setCounts(_ counts: [BrowserTabID: Int], except unreadable: Set<BrowserTabID>) async {
        await store.setBrowserNoteCounts(counts, except: unreadable)
    }
}

typealias BrowserNotesStore = TabNotesStore<BrowserTabTag>
typealias BrowserNotesService = TabNotesService<BrowserNotedTabs>

extension TabNotesStore where Tag == BrowserTabTag {
    init(database: DaemonDatabase?, root: URL) { self.init(table: .browser, database: database, root: root) }
}

extension TabNotesService where Tabs == BrowserNotedTabs {
    init(
        disk: BrowserNotesStore, store: StateStore, hub: EventHub, browser: BrowserService, attach: @escaping Attach, prompt: @escaping Prompt,
        hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.init(
            disk: disk, store: store, hub: hub, source: BrowserNotedTabs(store: store, browser: browser), attach: attach, prompt: prompt,
            hubCapacity: hubCapacity)
    }

    func list(_ id: BrowserTabID) async throws -> BrowserNotes {
        let session = try await source.live(id).session
        return BrowserNotes(sessionID: session.id, tabID: id, notes: try await list(id))
    }
    func add(_ params: BrowserNoteAddParams) async throws -> PromptNote { try await add(to: params.tabID, params.query, text: params.text) }
    func edit(_ params: BrowserNoteEditParams) async throws { try await edit(params.id, of: params.tabID, text: params.text) }
    func remove(_ target: BrowserNoteTarget) async throws { try await remove(target.id, of: target.tabID) }
    func setAgent(_ params: BrowserNoteAgentParams) async throws { try await setAgent(params.agentID, of: params.tabID) }
    func send(_ params: BrowserNoteSendParams) async throws {
        try await send(params.tabID, message: params.message, lastViewed: params.lastViewed, delivery: params.delivery)
    }
}

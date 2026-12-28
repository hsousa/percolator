import CoreGraphics
import Foundation
import PercolatorProtocol

/// The page of a browser tab, as its notes see it (#1646): the daemon looks elements up.
@MainActor
final class BrowserNotesTab: NotesTab {
    private let key: BrowserTabKey
    private let source: any BrowserNotesSource

    init(key: BrowserTabKey, source: any BrowserNotesSource) {
        self.key = key
        self.source = source
    }

    private var browserTab: BrowserTab? { session?.browserTabs?.first { $0.id == key.tab } }

    var sessionID: SessionID { key.session }
    var session: Session? { source.session(key.session) }
    var tab: (any NotedTab)? { browserTab }
    var isOnApp: Bool { false }
    var linkGeneration: Int { source.linkGeneration }
    var place: String? { browserTab?.url }
    func isSamePlace(_ one: String, _ other: String) -> Bool { BrowserURL.isSameDocument(one, other) }
    var looksAreLocal: Bool { false }

    func changes() -> AsyncStream<[PromptNote]> { source.browserNotesEvents(for: key.tab).newest(\.notes) }
    func list() async throws -> [PromptNote] { try await source.browserNotes(of: key.tab).notes }
    func add(_ query: NoteQuery) async throws -> PromptNote {
        try await source.addBrowserNote(BrowserNoteAddParams(tabID: key.tab, query: Self.query(query), text: ""))
    }
    func edit(_ id: String, text: String) async throws {
        try await source.editBrowserNote(BrowserNoteEditParams(tabID: key.tab, id: id, text: text))
    }
    func remove(_ id: String) async throws { try await source.removeBrowserNote(BrowserNoteTarget(tabID: key.tab, id: id)) }
    func setAgent(_ agent: AgentID) async throws {
        try await source.setBrowserNotesAgent(BrowserNoteAgentParams(tabID: key.tab, agentID: agent))
    }
    func send(message: String?, lastViewed: AgentID?, delivery: PromptDelivery) async throws {
        try await source.sendBrowserNotes(BrowserNoteSendParams(tabID: key.tab, message: message, lastViewed: lastViewed, delivery: delivery))
    }

    private static func query(_ query: NoteQuery) -> PageElementQuery {
        switch query {
        case .point(let point): PageElementQuery(x: point.x, y: point.y)
        case .found(let target): PageElementQuery(selector: selector(target))
        case .move(.parent, let target, _): PageElementQuery(selector: selector(target), move: .parent)
        case .move(.child, let target, let point):
            PageElementQuery(x: point.map { Double($0.x) }, y: point.map { Double($0.y) }, selector: selector(target), move: .child)
        }
    }

    private static func selector(_ target: PromptNoteTarget) -> [String] {
        if case .element(let element) = target { element.selector } else { [] }
    }

    func find(_ query: NoteQuery, for look: NoteLook) async throws -> NoteFound {
        let found = try await lookUp(Self.query(query), hover: look == .hover)
        return NoteFound(target: found.element.map(PromptNoteTarget.element), isSuperseded: found.superseded == true)
    }

    private func lookUp(_ query: PageElementQuery, hover: Bool = false) async throws -> BrowserNoteFound {
        try await source.lookUpPageElement(BrowserNoteLookupParams(tabID: key.tab, query: query, hover: hover ? true : nil))
    }

    func isHere(_ note: PromptNote) -> Bool {
        guard let url = browserTab?.url, let view = note.view else { return false }
        return BrowserURL.isSameDocument(view.url, url)
    }

    func places(of notes: [PromptNote]) async -> [String: PromptNoteTarget?] {
        var places: [String: PromptNoteTarget?] = [:]
        let lookups = notes.compactMap { note -> (String, Task<BrowserNoteFound, any Error>)? in
            guard case .element = note.target, note.target.canBeFound else { return nil }
            return (note.id, Task { try await lookUp(Self.query(.found(note.target))) })
        }
        var view: PageView?
        for (id, lookup) in lookups {
            switch await lookup.result {
            case .success(let found):
                view = found.view ?? view
                places[id] = .some(found.element.map(PromptNoteTarget.element))
            case .failure(let error as ProtocolError) where error.code == .notFound: places[id] = .some(nil)
            case .failure: break
            }
        }
        let fixed = notes.filter { if case .element = $0.target { !$0.target.canBeFound } else { false } }
        guard !fixed.isEmpty, !Task.isCancelled else { return places }
        if view == nil { view = try? await lookUp(PageElementQuery(selector: [":root"])).view }
        guard let view else { return places }
        for note in fixed { places[note.id] = .some(Self.scrolled(note, to: view)) }
        return places
    }

    /// Where a note's element is after scrolling, when it can't be asked for: it moved with the page.
    private static func scrolled(_ note: PromptNote, to now: PageView) -> PromptNoteTarget? {
        guard case .element(var element) = note.target, let then = note.view, now.width > 0, now.height > 0 else { return nil }
        element.x = (element.x * then.width + then.scrollX - now.scrollX) / now.width
        element.y = (element.y * then.height + then.scrollY - now.scrollY) / now.height
        element.width *= then.width / now.width
        element.height *= then.height / now.height
        element.isShown = element.x < 1 && element.y < 1 && element.x + element.width > 0 && element.y + element.height > 0
        return .element(element)
    }
}

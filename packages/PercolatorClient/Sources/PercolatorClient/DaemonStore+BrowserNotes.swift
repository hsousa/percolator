import Foundation
import PercolatorProtocol

/// What notes on a page ask of the daemon (`DaemonStore`; a fake in tests).
@MainActor
public protocol BrowserNotesSource: AnyObject {
    func session(_ id: SessionID) -> Session?
    /// +1 per daemon link: changes made meanwhile sent this client no event.
    var linkGeneration: Int { get }
    func browserNotesEvents(for tab: BrowserTabID) -> AsyncStream<BrowserNotes>
    func browserNotes(of tab: BrowserTabID) async throws -> BrowserNotes
    func lookUpPageElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound
    func addBrowserNote(_ params: BrowserNoteAddParams) async throws -> PromptNote
    func editBrowserNote(_ params: BrowserNoteEditParams) async throws
    func removeBrowserNote(_ target: BrowserNoteTarget) async throws
    func setBrowserNotesAgent(_ params: BrowserNoteAgentParams) async throws
    func sendBrowserNotes(_ params: BrowserNoteSendParams) async throws
}

/// Page notes (#1646, ADR 0069): plain requests; a tab's notes come back as the event `browser.notes`.
extension DaemonStore: BrowserNotesSource {
    /// Whether the connected daemon keeps page notes: UI hides them otherwise.
    public var supportsBrowserNotes: Bool { supports(method: "browser.notes.add") }

    public func browserNotes(of tab: BrowserTabID) async throws -> BrowserNotes {
        guard case .browserNotes(let notes) = try await sendNotes(.browserNotesList(BrowserTabTarget(tabID: tab)), tab: tab)
        else { throw ClientError.unexpectedResponse }
        return notes
    }

    public func lookUpPageElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound {
        guard case .browserNoteFound(let found) = try await sendNotes(.browserNotesLookup(params), tab: params.tabID)
        else { throw ClientError.unexpectedResponse }
        return found
    }

    public func addBrowserNote(_ params: BrowserNoteAddParams) async throws -> PromptNote {
        guard case .browserNote(let note) = try await sendNotes(.browserNotesAdd(params), tab: params.tabID)
        else { throw ClientError.unexpectedResponse }
        return note
    }

    public func editBrowserNote(_ params: BrowserNoteEditParams) async throws {
        try await sendAcceptedNotes(.browserNotesEdit(params), tab: params.tabID)
    }

    public func removeBrowserNote(_ target: BrowserNoteTarget) async throws {
        try await sendAcceptedNotes(.browserNotesRemove(target), tab: target.tabID)
    }

    public func setBrowserNotesAgent(_ params: BrowserNoteAgentParams) async throws {
        try await sendAcceptedNotes(.browserNotesSetAgent(params), tab: params.tabID)
    }

    public func sendBrowserNotes(_ params: BrowserNoteSendParams) async throws {
        try await sendAcceptedNotes(.browserNotesSend(params), tab: params.tabID)
    }

    /// `tab`'s notes, each time they change (`NotesStreams`).
    public func browserNotesEvents(for tab: BrowserTabID) -> AsyncStream<BrowserNotes> { browserNotesStreams.stream(for: tab) }

    private func sendNotes(_ request: Request, tab: BrowserTabID) async throws -> Response {
        try await send(request, holdingTopicOf: browserSession(of: tab))
    }

    private func sendAcceptedNotes(_ request: Request, tab: BrowserTabID) async throws {
        guard case .accepted = try await sendNotes(request, tab: tab) else { throw ClientError.unexpectedResponse }
    }
}

/// Streams of one kind of event, by tab (notes, an agent's pointer): the newest `buffer` wait. Nothing is replayed (notes: list
/// again after a reconnect); one ends when its consumer stops iterating.
@MainActor
final class TabStreams<Tag, Element: Sendable> {
    private let buffer: Int
    private var streams: [QualifiedID<Tag>: [UUID: AsyncStream<Element>.Continuation]] = [:]

    init(buffer: Int = 1) { self.buffer = buffer }

    var count: Int { streams.values.reduce(0) { $0 + $1.count } }

    func stream(for tab: QualifiedID<Tag>) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingNewest(buffer))
        let id = UUID()
        streams[tab, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.drop(tab, id) }
        }
        return stream
    }

    func deliver(_ element: Element, to tab: QualifiedID<Tag>) {
        for stream in (streams[tab] ?? [:]).values { stream.yield(element) }
    }

    private func drop(_ tab: QualifiedID<Tag>, _ id: UUID) {
        streams[tab]?[id] = nil
        if streams[tab]?.isEmpty == true { streams[tab] = nil }
    }
}
